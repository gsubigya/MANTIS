package agent

import (
	"context"
	"errors"
	"fmt"
)

// AbortCause names why an agent run's context was cancelled. Every cancellation
// site should attach one so the activity trace can report the real initiator.
type AbortCause struct {
	Code  string
	Short string
	Text  string
}

func (c *AbortCause) Error() string { return c.Text }

func cause(code, short, text string) *AbortCause {
	return &AbortCause{Code: code, Short: short, Text: text}
}

// Causef builds a cause that includes runtime-specific detail.
func Causef(code, short, format string, args ...any) *AbortCause {
	return &AbortCause{Code: code, Short: short, Text: fmt.Sprintf(format, args...)}
}

var (
	// Task-level execution context.
	AbortPausedByUser = cause("paused_by_user", "User paused the task",
		"The user paused the task via the task control API (POST /api/tasks/{id}/control, action=pause). This Planner/Worker run was actively canceled; running intents return to frontier(open) and are reclaimed and re-run from scratch after the task resumes")
	AbortPausedByOrchestrator = cause("paused_by_orchestrator", "Orchestrator Agent paused the task",
		"The Orchestrator Agent called the pause_task tool to pause this task. This Planner/Worker run was actively canceled; running intents return to frontier(open) and re-execute after resuming")
	AbortTaskDeleted = cause("task_deleted", "Task deleted",
		"Task is being deleted (DELETE /api/tasks/{id}); the deletion barrier canceled the Planner, Workers and main Agent currently running for this task; the results of this run will no longer be used")
	AbortPausedOnReload = cause("paused_on_reload", "Backend restored the task's paused state",
		"On startup the backend restored the task's paused state from the state persisted in the database. This run was canceled; normally no Agents are running during recovery")
	AbortGoalMet = cause("goal_met", "Task goal achieved",
		"The Planner determined the task goal had been achieved and marked the task as done, then canceled the still-running Workers; those intents are marked stopped rather than failed")
	AbortSettleDrainTimeout = cause("settle_drain_timeout", "Timeout wrap-up grace expired",
		"After the task reached timeout, it waited for running Workers to finish gracefully, but the 90-second drain grace period was still not enough, so a hard cancel was performed; intents are marked exhausted, and facts and assets already written during the wrap-up phase are preserved")

	// Per-work context.
	AbortKilledByPlanner = cause("killed_by_planner", "Planner terminated this intent",
		"The Planner called kill_work to actively terminate this intent, usually meaning it went off track or no longer has value; the intent is marked stopped and is not reclaimed automatically")
	AbortWorkPausedByUser = cause("work_paused_by_user", "User paused this Worker intent",
		"The user paused the running Worker. This call was canceled and the intent moved to paused; all registered intents, facts, vulnerabilities and activity records are preserved, and it re-runs from scratch after resuming")
	AbortWorkCancelledByUser = cause("work_cancelled_by_user", "User deleted this Worker intent",
		"The user deleted the running Worker. This call was canceled; after the Worker exits the write section, the server handles the intent according to the deletion mode chosen by the user â€” a soft delete only marks it deleted and keeps all output, while a hard delete cascades the intent and downstream nodes supported only by it")
	AbortWorkFinished = cause("work_finished", "Worker finished; context released",
		"The Worker finished normally and the engine released its context resources in detachWork. This is not an interruption; if it appears in interruption messages, it means the cancellation and the teardown event raced")
	AbortPausedRaceGuard = cause("paused_race_guard", "Task paused; run not started",
		"While the task is paused, the engine refuses to issue a new execution context, preventing a race between claim and pause from letting a Worker keep starting; claimed intents return to frontier")

	// Main Agent and standalone conversation contexts.
	AbortChatStoppedByUser = cause("chat_stopped_by_user", "User stopped this conversation turn",
		"The user clicked stop, actively aborting this turn of the main Agent or session Agent. Activity records already produced are preserved, and the next message can still be sent")
	AbortChatPausedWithTask = cause("chat_paused_with_task", "Task paused; main chat aborted",
		"When the user paused the task, the running main Agent conversation was canceled too. Activity records already produced are preserved; this turn's messages will not be replayed automatically after the task resumes")
	AbortChatTurnFinished = cause("chat_turn_finished", "Turn finished; context released",
		"This conversation turn ended normally and the server is releasing the turn's context resources. This is not an interruption; if it appears in interruption messages, it means the cancellation and the teardown event raced")

	// Process-level and per-run hard backstop.
	AbortShutdown = cause("shutdown", "Backend process is shutting down",
		"The backend process received SIGINT or SIGTERM and is restarting, updating or shutting down. All running Agents will be canceled; after restart, leftover running intents are reset to open and re-executed")
	AbortRunHardTimeout = cause("run_hard_timeout", "Single-run hard timeout reached",
		"A single run exceeded the soft wall-clock budget plus the extra grace period, meaning a model request or a tool did not return for a long time, so normal turn-boundary wrap-up could not be performed. Focus on the last tool call that had not returned before the interruption")
)

// AbortReason resolves the named cause attached to a cancelled run context.
func AbortReason(ctx context.Context) (code, short, text string, ok bool) {
	c := context.Cause(ctx)
	if c == nil {
		return "", "", "", false
	}
	var ac *AbortCause
	if errors.As(c, &ac) {
		return ac.Code, ac.Short, ac.Text, true
	}
	switch {
	case errors.Is(c, context.DeadlineExceeded):
		return "deadline_exceeded", "Upstream context reached its deadline",
			"Upstream context reached its deadline, but the party that set it did not attach a named cause via WithTimeoutCause: " + c.Error(), true
	case errors.Is(c, context.Canceled):
		return "canceled_no_cause", "Canceler did not attach a named cause",
			"Upstream context was canceled, but the canceler did not attach a named cause via context.WithCancelCause; register a cause in agent/cancelcause.go and wire it into the cancellation site", true
	default:
		return "other", firstLine(c.Error(), 80), c.Error(), true
	}
}
