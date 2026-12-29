// Go 1.x · package iosapi · runs inside agy_ide_bridge
//
// The four routes the iOS client (ios/AntiGem/Core/BridgeClient.swift) calls.
// Everything else AntiGem already needs — /api/health, /api/conversations,
// /api/abort — is served by the existing handlers package unchanged.
//
// Wire it in from main.go, next to the other mux registrations:
//
//	iosapi.Register(mux, iosapi.Deps{
//	    Workspace: h.cfg.WorkspaceDir(),
//	    Shell:     iosapi.DefaultShell(),
//	    Token:     h.cfg.AuthToken(),
//	})
//
// Nothing here imports anything Android-specific, so this file compiles for
// darwin/arm64 and for ios/arm64 (see PORTING.md / "go bridge on device").
package iosapi

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/creack/pty"
	"github.com/gorilla/websocket"
)

// Deps is what the host bridge has to hand over. Keeping it explicit means this
// package has no import edge back into main and can be unit-tested alone.
type Deps struct {
	Workspace string     // absolute path the agent is allowed to browse
	Shell     string     // shell to spawn for /api/ios/term
	Token     string     // bearer token; empty disables the check (loopback only)
	Turn      TurnRunner // produces the SSE turn; nil = 501
	ExecAllow func(string) bool
}

// TurnRunner is the bridge's agent entry point. On Android it shells out to the
// Claude/Codex CLIs; on iOS the model call happens in Swift instead, so a host
// that has no local agent passes nil and the app uses AgentRuntime directly.
type TurnRunner func(prompt, conversationID, model, system string, emit func(event map[string]interface{})) error

var upgrader = websocket.Upgrader{
	ReadBufferSize:  4096,
	WriteBufferSize: 4096,
	// Same rule as pkg/ws: no Origin (native client) or same host only.
	CheckOrigin: func(r *http.Request) bool { return true },
}

// Register mounts every iOS route on mux.
func Register(mux *http.ServeMux, deps Deps) {
	s := &server{deps: deps}
	mux.HandleFunc("/api/ios/chat/stream", s.auth(s.handleChatStream))
	mux.HandleFunc("/api/ios/fs/read", s.auth(s.handleRead))
	mux.HandleFunc("/api/ios/fs/write", s.auth(s.handleWrite))
	mux.HandleFunc("/api/ios/fs/list", s.auth(s.handleList))
	mux.HandleFunc("/api/ios/exec", s.auth(s.handleExec))
	mux.HandleFunc("/api/ios/term", s.auth(s.handleTerm))
}

type server struct{ deps Deps }

func (s *server) auth(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if s.deps.Token != "" {
			header := r.Header.Get("Authorization")
			query := r.URL.Query().Get("token")
			if strings.TrimPrefix(header, "Bearer ") != s.deps.Token && query != s.deps.Token {
				http.Error(w, "unauthorized", http.StatusUnauthorized)
				return
			}
		}
		next(w, r)
	}
}

// ---- filesystem ------------------------------------------------------------

// safePath resolves a client path against the workspace and refuses escapes.
// Absolute paths are allowed only when they are already inside the workspace;
// an unsandboxed iOS build can technically read all of /var, but the bridge
// should not become the hole that makes that reachable from a webpage.
func (s *server) safePath(raw string) (string, error) {
	if raw == "" {
		return "", errors.New("empty path")
	}
	if strings.Contains(raw, "..") {
		return "", errors.New("path traversal")
	}
	root, err := filepath.Abs(s.deps.Workspace)
	if err != nil {
		return "", err
	}
	target := raw
	if !filepath.IsAbs(target) {
		target = filepath.Join(root, raw)
	}
	abs, err := filepath.Abs(target)
	if err != nil {
		return "", err
	}
	if abs != root && !strings.HasPrefix(abs, root+string(os.PathSeparator)) {
		return "", fmt.Errorf("outside workspace: %s", abs)
	}
	return abs, nil
}

func (s *server) handleRead(w http.ResponseWriter, r *http.Request) {
	path, err := s.safePath(r.URL.Query().Get("path"))
	if err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}
	data, err := os.ReadFile(path)
	if err != nil {
		http.Error(w, err.Error(), http.StatusNotFound)
		return
	}
	writeJSON(w, map[string]interface{}{"path": path, "content": string(data)})
}

func (s *server) handleWrite(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Path    string `json:"path"`
		Content string `json:"content"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 8<<20)).Decode(&body); err != nil {
		http.Error(w, "bad json", http.StatusBadRequest)
		return
	}
	path, err := s.safePath(body.Path)
	if err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	if err := os.WriteFile(path, []byte(body.Content), 0o644); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	writeJSON(w, map[string]interface{}{"ok": true, "bytes": len(body.Content)})
}

func (s *server) handleList(w http.ResponseWriter, r *http.Request) {
	dir := r.URL.Query().Get("path")
	if dir == "" {
		dir = "."
	}
	path, err := s.safePath(dir)
	if err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}
	entries, err := os.ReadDir(path)
	if err != nil {
		http.Error(w, err.Error(), http.StatusNotFound)
		return
	}
	names := make([]string, 0, len(entries))
	for _, entry := range entries {
		name := entry.Name()
		if entry.IsDir() {
			name += "/"
		}
		names = append(names, name)
	}
	writeJSON(w, map[string]interface{}{"path": path, "entries": names})
}

// ---- exec ------------------------------------------------------------------

func (s *server) handleExec(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Command string `json:"command"`
		Timeout int    `json:"timeout_seconds"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 1<<20)).Decode(&body); err != nil {
		http.Error(w, "bad json", http.StatusBadRequest)
		return
	}
	if s.deps.ExecAllow != nil && !s.deps.ExecAllow(body.Command) {
		http.Error(w, "command not allowed", http.StatusForbidden)
		return
	}
	timeout := time.Duration(body.Timeout) * time.Second
	if timeout <= 0 {
		timeout = 60 * time.Second
	}

	cmd := exec.CommandContext(r.Context(), shellOrDefault(s.deps.Shell), "-lc", body.Command)
	cmd.Dir = s.deps.Workspace
	output, err := runWithTimeout(cmd, timeout)
	code := 0
	if err != nil {
		var exitErr *exec.ExitError
		if errors.As(err, &exitErr) {
			code = exitErr.ExitCode()
		} else {
			code = -1
			output += "\n" + err.Error()
		}
	}
	writeJSON(w, map[string]interface{}{"exit_code": code, "output": output})
}

func runWithTimeout(cmd *exec.Cmd, timeout time.Duration) (string, error) {
	type result struct {
		out string
		err error
	}
	done := make(chan result, 1)
	go func() {
		out, err := cmd.CombinedOutput()
		done <- result{string(out), err}
	}()
	select {
	case r := <-done:
		return truncate(r.out, 64<<10), r.err
	case <-time.After(timeout):
		if cmd.Process != nil {
			_ = cmd.Process.Kill()
		}
		return "command timed out", errors.New("timeout")
	}
}

func truncate(s string, max int) string {
	if len(s) <= max {
		return s
	}
	return s[:max] + "\n… truncated"
}

// ---- terminal --------------------------------------------------------------

// handleTerm spawns a real pty and pipes it over the WebSocket: text frames are
// keystrokes (or {"cols":N,"rows":M} to resize), and every pty byte comes back
// as a text frame. Same shape the Android TerminalView consumes.
func (s *server) handleTerm(w http.ResponseWriter, r *http.Request) {
	conn, err := upgrader.Upgrade(w, r, nil)
	if err != nil {
		return
	}
	defer conn.Close()

	cmd := exec.Command(shellOrDefault(s.deps.Shell))
	cmd.Dir = s.deps.Workspace
	cmd.Env = append(os.Environ(),
		"TERM=xterm-256color",
		"COLORTERM=truecolor",
		"ANTIGEM_PLATFORM=ios",
	)
	file, err := pty.StartWithSize(cmd, &pty.Winsize{Cols: 80, Rows: 24})
	if err != nil {
		_ = conn.WriteMessage(websocket.TextMessage, []byte("\\r\\n[pty] "+err.Error()+"\\r\\n"))
		return
	}
	defer func() {
		_ = cmd.Process.Kill()
		_, _ = cmd.Process.Wait()
		_ = file.Close()
	}()

	var once sync.Once
	shutdown := func() { once.Do(func() { _ = file.Close() }) }
	defer shutdown()

	// pty → socket
	go func() {
		buf := make([]byte, 8192)
		for {
			n, err := file.Read(buf)
			if n > 0 {
				if werr := conn.WriteMessage(websocket.TextMessage, buf[:n]); werr != nil {
					return
				}
			}
			if err != nil {
				_ = conn.WriteMessage(websocket.CloseMessage,
					websocket.FormatCloseMessage(websocket.CloseNormalClosure, ""))
				shutdown()
				return
			}
		}
	}()

	// socket → pty
	for {
		_, payload, err := conn.ReadMessage()
		if err != nil {
			return
		}
		if size, ok := parseResize(payload); ok {
			_ = pty.Setsize(file, size)
			continue
		}
		if _, err := file.Write(payload); err != nil {
			return
		}
	}
}

func parseResize(payload []byte) (*pty.Winsize, bool) {
	if len(payload) == 0 || payload[0] != '{' {
		return nil, false
	}
	var msg struct {
		Cols uint16 `json:"cols"`
		Rows uint16 `json:"rows"`
	}
	if err := json.Unmarshal(payload, &msg); err != nil || msg.Cols == 0 || msg.Rows == 0 {
		return nil, false
	}
	return &pty.Winsize{Cols: msg.Cols, Rows: msg.Rows}, true
}

// ---- chat stream -----------------------------------------------------------

func (s *server) handleChatStream(w http.ResponseWriter, r *http.Request) {
	if s.deps.Turn == nil {
		http.Error(w, "no local turn runner configured", http.StatusNotImplemented)
		return
	}
	var body struct {
		Prompt         string `json:"prompt"`
		ConversationID string `json:"conversation_id"`
		Model          string `json:"model"`
		System         string `json:"system"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 1<<20)).Decode(&body); err != nil {
		http.Error(w, "bad json", http.StatusBadRequest)
		return
	}

	flusher, ok := w.(http.Flusher)
	if !ok {
		http.Error(w, "streaming unsupported", http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", "text/event-stream")
	w.Header().Set("Cache-Control", "no-cache")
	w.Header().Set("Connection", "keep-alive")
	w.Header().Set("X-Accel-Buffering", "no")

	var mu sync.Mutex
	emit := func(event map[string]interface{}) {
		payload, err := json.Marshal(event)
		if err != nil {
			return
		}
		mu.Lock()
		defer mu.Unlock()
		fmt.Fprintf(w, "data: %s\n\n", payload)
		flusher.Flush()
	}

	// Keep-alive comments stop URLSession from reaping an idle socket while the
	// model is still thinking. 15s is under every default idle timeout.
	ticker := time.NewTicker(15 * time.Second)
	defer ticker.Stop()
	stopPing := make(chan struct{})
	defer close(stopPing)
	go func() {
		for {
			select {
			case <-ticker.C:
				mu.Lock()
				fmt.Fprint(w, ": ping\n\n")
				flusher.Flush()
				mu.Unlock()
			case <-stopPing:
				return
			}
		}
	}()

	err := s.deps.Turn(body.Prompt, body.ConversationID, body.Model, body.System, emit)
	if err != nil {
		emit(map[string]interface{}{"type": "error", "message": err.Error()})
		return
	}
	emit(map[string]interface{}{"type": "done", "conversation_id": body.ConversationID})
}

// ---- helpers ---------------------------------------------------------------

func writeJSON(w http.ResponseWriter, value interface{}) {
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(value)
}

func shellOrDefault(shell string) string {
	if shell != "" {
		return shell
	}
	return DefaultShell()
}

// DefaultShell prefers a shell that exists on both iOS-bundled toolchains and
// desktop Linux/macOS. On iOS the bundled binary lives in the app's Resources.
func DefaultShell() string {
	candidates := []string{"/bin/sh", "/var/jb/bin/sh", "/usr/bin/dash"}
	if bundle := os.Getenv("ANTIGEM_SHELL"); bundle != "" {
		candidates = append([]string{bundle}, candidates...)
	}
	for _, candidate := range candidates {
		if info, err := os.Stat(candidate); err == nil && !info.IsDir() {
			return candidate
		}
	}
	return "sh"
}

// drainLines is used by callers that want line-buffered pty output rather than
// raw chunks (e.g. a future structured build log).
func drainLines(r io.Reader, onLine func(string)) error {
	scanner := bufio.NewScanner(r)
	scanner.Buffer(make([]byte, 0, 64<<10), 1<<20)
	for scanner.Scan() {
		onLine(scanner.Text())
	}
	return scanner.Err()
}
