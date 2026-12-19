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

// RunMaintenance applies the retention of the partitioned logs, completes partitioned indexes (built CONCURRENTLY, partition by
// partition), the lemma counts and the search backfill of videos that existed before
// those features, until done or until budget has passed (0: until done). All are
// no-ops once finished.
func (p *Pipeline) RunMaintenance(ctx context.Context, budget time.Duration) error {
	start := time.Now()
	if err := p.premiumUpkeep(ctx, start); err != nil {
		return err
	}
	if err := p.referralUpkeep(ctx, start); err != nil {
		return err
	}
	if err := p.retentionUpkeep(ctx, start); err != nil {
		return err
	}
	if err := p.Store.BuildPartitionIndexes(ctx, func(ix store.PartitionIndex) {
		p.Log.Info("partition index built", "index", ix.Index, "partition", ix.Partition, "parent", ix.Parent)
	}); err != nil {
		return err
	}
	if err := p.backfillLemmas(ctx, start, budget); err != nil {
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

// videoLemmasBatch videos per lemma backfill transaction (each tokenises one transcript).
const videoLemmasBatch = 200

// backfillLemmas counts the lemmas of videos subtitled before migration 00008 (channel
// pages' "Words you'll hear often here"), until done or the budget has passed.
func (p *Pipeline) backfillLemmas(ctx context.Context, start time.Time, budget time.Duration) error {
	total := 0
	for {
		n, done, err := p.Store.BackfillVideoLemmas(ctx, videoLemmasBatch)
		if err != nil {
			return err
		}
		total += n
		if done {
			if total > 0 {
				p.Log.Info("video lemma backfill finished", "videos", total)
			}
			return nil
		}
		if budget > 0 && time.Since(start) > budget {
			p.Log.Info("video lemma backfill paused (resumes next run)", "videos", total)
			return nil
		}
		if err := ctx.Err(); err != nil {
			return err
		}
	}
}

// deviceExpiryBatch Premium device slots freed per statement.
const deviceExpiryBatch = 1000

// premiumUpkeep (wave 3) frees the Premium slots of devices unused for 60 days and
// drops device-removal and store-notification records nobody needs any more.
func (p *Pipeline) premiumUpkeep(ctx context.Context, now time.Time) error {
	var total int64
	for {
		n, err := p.Store.ExpireInactiveDevices(ctx, now.Add(-store.DeviceInactiveAfter), deviceExpiryBatch)
		if err != nil {
			return err
		}
		total += n
		if n < deviceExpiryBatch {
			break
		}
	}
	if total > 0 {
		p.Log.Info("inactive premium devices removed", "devices", total)
	}
	if err := p.Store.PruneDeviceRemovals(ctx, now); err != nil {
		return err
	}
	for {
		n, err := p.Store.PruneIAPNotifications(ctx, now.AddDate(0, 0, -90), deviceExpiryBatch)
		if err != nil || n < deviceExpiryBatch {
			return err
		}
	}
}

// referralBatch is how many pending invite rewards one release call looks at.
const referralBatch = 500

// referralUpkeep (wave 3) pays inviters whose friends have started using the app, lets
// rewards of friends who never did lapse, and forgets claim IP hashes after two days.
func (p *Pipeline) referralUpkeep(ctx context.Context, now time.Time) error {
	paid, expired := 0, 0
	for {
		n, x, err := p.Store.ReleaseReferralRewards(ctx, nil, now, referralBatch)
		paid, expired = paid+n, expired+x
		if err != nil {
			return err
		}
		if n+x == 0 {
			break
		}
	}
	if paid+expired > 0 {
		p.Log.Info("invite rewards settled", "paid", paid, "lapsed", expired)
	}
	return p.Store.PruneReferralIPs(ctx, now)
}

// PartitionsAhead is how many months of partitions beyond the current one are kept
// ready for the monthly partitioned logs (the 5-minute sweep keeps 2 ready as well).
const PartitionsAhead = 3

// retentionUpkeep keeps future partitions of events and rec_requests ready and drops the
// months that are entirely past EVENTS_RETENTION_DAYS / REC_REQUESTS_RETENTION_DAYS
// (0 keeps everything).
func (p *Pipeline) retentionUpkeep(ctx context.Context, now time.Time) error {
	for _, t := range []struct {
		table string
		days  int
	}{{store.EventsTable, p.Cfg.EventsRetentionDays}, {store.RecRequestsTable, p.Cfg.RecRequestsRetentionDays}} {
		if err := p.Store.EnsureMonthlyPartitions(ctx, t.table, PartitionsAhead); err != nil {
			return err
		}
		if t.days <= 0 {
			continue
		}
		dropped, err := p.Store.DropPartitionsBefore(ctx, t.table, now.AddDate(0, 0, -t.days))
		if len(dropped) > 0 {
			p.Log.Info("old partitions dropped", "table", t.table, "partitions", dropped, "retention_days", t.days)
		}
		if err != nil {
			return err
		}
	}
	return nil
}
