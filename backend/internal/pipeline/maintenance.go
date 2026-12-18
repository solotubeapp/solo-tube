package pipeline

import (
	"context"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// TaskDBMaintenance runs the resumable database upkeep jobs (store/maintenance.go).
const TaskDBMaintenance = "maintenance:db"

// MaintenanceBudget bounds one hourly run; whatever is left continues in the next one.
// It stays below the task's timeout (see the worker's periodic list).
const MaintenanceBudget = 40 * time.Minute

// videoSearchBatch videos per backfill transaction: each builds a transcript vector, so
// a batch takes well under a second and never holds locks for long.
const videoSearchBatch = 200

// RunMaintenance completes partitioned indexes (built CONCURRENTLY, partition by
// partition) and the search backfill of videos that existed before search, until done
// or until budget has passed (0: until done). Both are no-ops once finished.
func (p *Pipeline) RunMaintenance(ctx context.Context, budget time.Duration) error {
	start := time.Now()
	if err := p.Store.BuildPartitionIndexes(ctx, func(ix store.PartitionIndex) {
		p.Log.Info("partition index built", "index", ix.Index, "partition", ix.Partition, "parent", ix.Parent)
	}); err != nil {
		return err
	}
	total := 0
	for {
		n, done, err := p.Store.BackfillVideoSearch(ctx, videoSearchBatch)
		if err != nil {
			return err
		}
		total += n
		if done {
			if total > 0 {
				p.Log.Info("video search backfill finished", "videos", total)
			}
			return nil
		}
		if budget > 0 && time.Since(start) > budget {
			p.Log.Info("video search backfill paused (resumes next run)", "videos", total)
			return nil
		}
		if err := ctx.Err(); err != nil {
			return err
		}
	}
}
