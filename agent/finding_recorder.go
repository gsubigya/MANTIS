package agent

import (
	"context"

	"github.com/mantis-platform/mantis/db"
)

// FindingRecorder is injected by the host; agents never synthesize or copy
// evidence bodies themselves. Its implementation owns the atomic write.
type FindingRecorder interface {
	Record(context.Context, db.RecordFindingInput, []db.TrafficRef) (*db.RecordedFinding, error)
}

// Tool-use guidance is appended without replacing the user's editable prompt.
// It does not require capture or claim that unavailable traffic tools exist.
const findingTrafficGuidance = "\n\n**Vulnerability Traffic Evidence (optional)**: When reporting a vulnerability with report_finding, if you have HTTP requests/responses you have reviewed and confirmed to support the conclusion, you may use traffic_refs to bind real IDs in reproduction order; domain and time are only candidate filters and do not imply attribution. For non-HTTP vulnerabilities such as TCP, uncollected traffic or no exact match, omit it or pass [], keep other verifiable evidence such as command output and logs in evidence, and preferably explain why nothing was bound. Do not guess IDs and do not re-probe just to obtain packets."

func (t *ToolSet) SetFindingRecorder(r FindingRecorder)   { t.findingRecorder = r }
func (w *Worker) SetFindingRecorder(r FindingRecorder)    { w.findingRecorder = r }
func (p *Planner) SetFindingRecorder(r FindingRecorder)   { p.findingRecorder = r }
func (m *MainAgent) SetFindingRecorder(r FindingRecorder) { m.findingRecorder = r }
