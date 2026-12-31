package ai

import "core:mem"
import "core:strings"
import "core:sync"
import "core:thread"
import jnet "jatelo:net"

Session_Status :: enum u8 {
	Idle,
	Running,
	Cancelling,
	Done,
	Error,
}

@(private="file")
Queued_Event :: struct {
	generation: u64,
	ev:         Stream_Event,
}

Async_Session :: struct {
	mu:                sync.Mutex,
	events:            [dynamic]Queued_Event,
	status:            Session_Status,
	cancel_flag:       bool,
	generation:        u64,
	worker:            ^thread.Thread,
	wake_cb:           proc(user: rawptr),
	wake_user:         rawptr,
	dns_resolver:      DNS_Resolver_Proc,
	dns_resolver_user: rawptr,
	acp_persistent:    ACP_Persistent_Session,
	allocator:         mem.Allocator,
}

@(private="file")
Worker_Job_Kind :: enum u8 {
	Prompt,
	Health_Check,
}

@(private="file")
Worker_Job :: struct {
	session:           ^Async_Session,
	kind:              Worker_Job_Kind,
	generation:        u64,
	cfg:               Inference_Config,
	req:               Prompt_Request,
	transport:         jnet.Transport,
	acp_override_argv: []string,
	dns_resolver:      DNS_Resolver_Proc,
	dns_resolver_user: rawptr,
	tool_executor:     Tool_Executor,
	max_tool_rounds:   int,
	persistent:        bool,
	mcp_servers:       []ACP_MCP_Server_Spec,
	selection_delta:   string,
	allocator:         mem.Allocator,
}

session_init :: proc(s: ^Async_Session, allocator := context.allocator) {
	if s == nil {
		return
	}
	s^ = Async_Session{
		events    = make([dynamic]Queued_Event, 0, 16, allocator),
		status    = .Idle,
		allocator = allocator,
	}
}

session_set_wake :: proc(s: ^Async_Session, cb: proc(user: rawptr), user: rawptr = nil) {
	if s == nil {
		return
	}
	sync.mutex_lock(&s.mu)
	s.wake_cb = cb
	s.wake_user = user
	sync.mutex_unlock(&s.mu)
}

@(private="file")
join_worker_if_any :: proc(s: ^Async_Session) {
	sync.mutex_lock(&s.mu)
	w := s.worker
	s.worker = nil
	sync.mutex_unlock(&s.mu)
	if w != nil {
		thread.join(w)
		thread.destroy(w)
	}
}

session_cancel :: proc(s: ^Async_Session) {
	if s == nil {
		return
	}
	sync.atomic_store(&s.cancel_flag, true)
	sync.mutex_lock(&s.mu)
	if s.status == .Running {
		s.status = .Cancelling
	}
	sync.mutex_unlock(&s.mu)
}

session_wait_idle :: proc(s: ^Async_Session) {
	if s == nil {
		return
	}
	sync.atomic_store(&s.cancel_flag, true)
	join_worker_if_any(s)
}

session_reset_acp :: proc(s: ^Async_Session) {
	if s == nil {
		return
	}
	sync.atomic_store(&s.cancel_flag, true)
	join_worker_if_any(s)
	acp_persistent_destroy(&s.acp_persistent)
}

session_destroy :: proc(s: ^Async_Session) {
	if s == nil {
		return
	}
	sync.atomic_store(&s.cancel_flag, true)
	sync.mutex_lock(&s.mu)
	s.wake_cb = nil
	s.wake_user = nil
	sync.mutex_unlock(&s.mu)

	join_worker_if_any(s)
	acp_persistent_destroy(&s.acp_persistent)

	sync.mutex_lock(&s.mu)
	alloc := s.allocator
	for &q in s.events {
		destroy_stream_event(&q.ev, alloc)
	}
	delete(s.events)
	s.events = nil
	s.status = .Idle
	sync.mutex_unlock(&s.mu)
}

@(private="file")
session_push_event :: proc(s: ^Async_Session, gen: u64, ev: Stream_Event) {
	if s == nil {
		return
	}
	sync.mutex_lock(&s.mu)
	wake_cb := s.wake_cb
	wake_user := s.wake_user
	if gen == s.generation {
		cloned := clone_stream_event(ev, s.allocator)
		append(&s.events, Queued_Event{generation = gen, ev = cloned})
		if ev.kind == .Done {
			s.status = .Done
		} else if ev.kind == .Error {
			s.status = .Error
		}
	}
	sync.mutex_unlock(&s.mu)

	if wake_cb != nil {
		wake_cb(wake_user)
	}
}

@(private="file")
worker_sink_cb :: proc(user: rawptr, ev: Stream_Event) {
	job := cast(^Worker_Job)user
	if job == nil || job.session == nil {
		return
	}
	session_push_event(job.session, job.generation, ev)
}

@(private="file")
destroy_worker_job :: proc(job: ^Worker_Job) {
	if job == nil {
		return
	}
	alloc := job.allocator
	destroy_inference_config(&job.cfg, alloc)
	destroy_prompt_request(&job.req, alloc)
	if len(job.acp_override_argv) > 0 {
		for a in job.acp_override_argv {
			if len(a) > 0 { delete(a, alloc) }
		}
		delete(job.acp_override_argv, alloc)
	}
	destroy_mcp_server_specs(&job.mcp_servers, alloc)
	if len(job.selection_delta) > 0 {
		delete(job.selection_delta, alloc)
	}
	if job.tool_executor.destroy_user != nil && job.tool_executor.user != nil {
		job.tool_executor.destroy_user(job.tool_executor.user, alloc)
		job.tool_executor.user = nil
	}
	free(job, alloc)
}

@(private="file")
session_worker_proc :: proc(t: ^thread.Thread) {
	job := cast(^Worker_Job)t.data
	if job == nil {
		return
	}
	context.allocator = job.allocator
	defer free_all(context.temp_allocator)
	defer destroy_worker_job(job)

	s := job.session
	switch job.kind {
	case .Prompt:
		if provider_is_acp(job.cfg.provider) {
			if job.persistent {
				acp_run_prompt_persistent(
					&s.acp_persistent,
					job.cfg,
					job.req,
					&s.cancel_flag,
					worker_sink_cb,
					job,
					job.acp_override_argv,
					job.mcp_servers,
					job.selection_delta,
					s.allocator,
				)
			} else {
				acp_run_prompt_oneshot(
					job.cfg,
					job.req,
					&s.cancel_flag,
					worker_sink_cb,
					job,
					job.acp_override_argv,
				)
			}
		} else {
			direct_run_prompt_with_tools(
				job.cfg,
				job.req,
				job.transport,
				&s.cancel_flag,
				worker_sink_cb,
				job,
				job.tool_executor,
				job.max_tool_rounds,
				job.dns_resolver,
				job.dns_resolver_user,
			)
		}
	case .Health_Check:
		ok := false
		summary := ""
		if provider_is_acp(job.cfg.provider) {
			ok, summary = acp_test_connection(job.cfg, &s.cancel_flag, job.acp_override_argv, context.temp_allocator)
		} else {
			ok, summary = direct_test_connection(
				job.cfg,
				job.transport,
				&s.cancel_flag,
				job.dns_resolver,
				job.dns_resolver_user,
				context.temp_allocator,
			)
		}
		if ok {
			session_push_event(s, job.generation, Stream_Event{kind = .Delta, text = summary})
			session_push_event(s, job.generation, Stream_Event{kind = .Done})
		} else {
			session_push_event(s, job.generation, Stream_Event{kind = .Error, err_msg = summary})
		}
	}
}

@(private="file")
clone_argv :: proc(argv: []string, alloc: mem.Allocator) -> []string {
	if len(argv) == 0 {
		return nil
	}
	out := make([]string, len(argv), alloc)
	for a, i in argv {
		out[i] = strings.clone(a, alloc)
	}
	return out
}

@(private="file")
session_launch_job :: proc(
	s: ^Async_Session,
	kind: Worker_Job_Kind,
	cfg: Inference_Config,
	req: Prompt_Request,
	transport: jnet.Transport,
	acp_override_argv: []string,
	tool_executor: Tool_Executor = {},
	max_tool_rounds: int = DEFAULT_MAX_TOOL_ROUNDS,
	persistent: bool = false,
	mcp_servers: []ACP_MCP_Server_Spec = nil,
	selection_delta: string = "",
) {
	if s == nil {
		if tool_executor.destroy_user != nil && tool_executor.user != nil {
			tool_executor.destroy_user(tool_executor.user, context.allocator)
		}
		return
	}
	sync.atomic_store(&s.cancel_flag, true)
	join_worker_if_any(s)

	sync.mutex_lock(&s.mu)
	s.generation += 1
	gen := s.generation
	for &q in s.events {
		destroy_stream_event(&q.ev, s.allocator)
	}
	clear(&s.events)
	s.status = .Running
	dns_res := s.dns_resolver
	dns_usr := s.dns_resolver_user
	alloc := s.allocator
	sync.mutex_unlock(&s.mu)

	sync.atomic_store(&s.cancel_flag, false)

	job := new(Worker_Job, alloc)
	job^ = Worker_Job{
		session           = s,
		kind              = kind,
		generation        = gen,
		cfg               = clone_inference_config(cfg, alloc),
		req               = clone_prompt_request(req, alloc),
		transport         = transport,
		acp_override_argv = clone_argv(acp_override_argv, alloc),
		dns_resolver      = dns_res,
		dns_resolver_user = dns_usr,
		tool_executor     = tool_executor,
		max_tool_rounds   = max_tool_rounds,
		persistent        = persistent,
		mcp_servers       = clone_mcp_server_specs(mcp_servers, alloc),
		selection_delta   = strings.clone(selection_delta, alloc) if len(selection_delta) > 0 else "",
		allocator         = alloc,
	}

	w := thread.create(session_worker_proc)
	if w == nil {
		destroy_worker_job(job)
		session_push_event(s, gen, Stream_Event{kind = .Error, err_msg = "Failed to spawn AI worker thread"})
		return
	}
	w.data = job
	sync.mutex_lock(&s.mu)
	s.worker = w
	sync.mutex_unlock(&s.mu)
	thread.start(w)
}

session_start_prompt :: proc(
	s: ^Async_Session,
	cfg: Inference_Config,
	req: Prompt_Request,
	transport: jnet.Transport = {},
	acp_override_argv: []string = nil,
	tool_executor: Tool_Executor = {},
	max_tool_rounds: int = DEFAULT_MAX_TOOL_ROUNDS,
	persistent: bool = false,
	mcp_servers: []ACP_MCP_Server_Spec = nil,
	selection_delta: string = "",
) {
	session_launch_job(s, .Prompt, cfg, req, transport, acp_override_argv, tool_executor, max_tool_rounds, persistent, mcp_servers, selection_delta)
}

session_start_health_check :: proc(
	s: ^Async_Session,
	cfg: Inference_Config,
	transport: jnet.Transport = {},
	acp_override_argv: []string = nil,
) {
	session_launch_job(s, .Health_Check, cfg, {}, transport, acp_override_argv)
}

session_poll_events :: proc(
	s: ^Async_Session,
	out: ^[dynamic]Stream_Event,
	allocator := context.temp_allocator,
) -> (int, Session_Status) {
	if s == nil {
		return 0, .Idle
	}
	sync.mutex_lock(&s.mu)
	count := 0
	for &q in s.events {
		if q.generation == s.generation && out != nil {
			append(out, clone_stream_event(q.ev, allocator))
			count += 1
		}
		destroy_stream_event(&q.ev, s.allocator)
	}
	clear(&s.events)
	st := s.status
	sync.mutex_unlock(&s.mu)
	return count, st
}
