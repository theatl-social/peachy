# frozen_string_literal: true

# Sidekiq keeps at most 10_000 jobs in the dead set by default and trims the
# oldest beyond that. Ingress jobs only get 8 retries (about 1.5 hours), so a
# long outage fills the dead set within hours and the overflow is discarded for
# good, which happened on 2026-12-05. Keep more so they can still be retried.
#
# Kept in its own file rather than in config/sidekiq.yml so upstream merges
# never conflict with it.
Sidekiq.configure_server do |config|
  config[:dead_max_jobs] = ENV.fetch('SIDEKIQ_DEAD_MAX_JOBS', 100_000).to_i
end
