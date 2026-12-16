# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Local quote creation stock parity', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication'

  let(:scopes) { 'write:statuses' }
  let(:public_quote_policy) { InteractionPolicy::POLICY_FLAGS[:public] << 16 }
  let(:quoted_status) { Fabricate(:status, visibility: :public, quote_approval_policy: public_quote_policy) }
  let(:actor) { user.account }
  let(:posted_status) { Status.account_feed_statuses(actor.id, limit: 2).sole }

  before do
    headers # Create the actor and OAuth token before observing the request.
    quoted_status
  end

  it 'commits pending creation, access, and acceptance in order before validation and distribution', :aggregate_failures do
    StatusFixture.counts(quoted_status.status_stat, quotes_count: 4)
    expect(StatusGraphQueries::InsertConversation).to receive(:call).once.ordered.and_call_original
    expect(Posting::Queries::InsertStatus).to receive(:call).once.ordered.and_call_original
    expect(StatusGraphQueries::SetConversationRoot).to receive(:call).once.ordered.and_call_original
    expect(Quotes::Queries::InsertQuote).to receive(:call).once.ordered.and_call_original
    allow(TriggerWebhookWorker).to receive(:perform_async).and_call_original
    expect(TriggerWebhookWorker).to receive(:perform_async).with('status.created', 'Status', kind_of(Integer)).once.ordered.and_wrap_original do |enqueue, event, model, id|
      expect(ApplicationRecord.current_transaction).not_to be_open
      pending = Quote.find_by!(status_id: id)
      expect(pending).to be_pending
      expect(pending.status.conversation).to have_attributes(parent_status_id: id, parent_account_id: actor.id)
      expect(pending.status.uri).to be_nil
      expect(pending.status.mentions).to be_empty
      enqueue.call(event, model, id)
    end
    expect(AccountStatQueries::UpsertStatusesCount).to receive(:call).once.ordered.and_call_original
    expect(Posting::Queries::StoreUri).to receive(:call).once.ordered.and_call_original
    expect(StatusGraphQueries::InsertMention).to receive(:call).once.ordered.and_call_original
    expect(Quotes::Queries::UpdateQuote).to receive(:call).once.ordered.and_call_original
    expect(StatusGraphQueries::UpdateStatusStat).to receive(:call).once.ordered.and_call_original
    allow(Rails.cache).to receive(:delete).and_call_original
    expect(Rails.cache).to receive(:delete).with(%r{\Av3:statuses/\d+\z}).once.ordered.and_wrap_original do |delete, key|
      expect(StatusStat.for_status(quoted_status.id).quotes_count).to eq(5)
      delete.call(key)
    end
    expect(Rails.cache).to receive(:delete).with(%r{\Astatuses/show:v3:statuses/\d+\z}).once.ordered.and_call_original
    expect(Antispam).to receive(:new).with(an_instance_of(Status)).once.ordered.and_call_original
    expect(TriggerWebhookWorker).to receive(:perform_async).with('status.updated', 'Status', kind_of(Integer)).once.ordered.and_call_original
    expect(LinkCrawlWorker).to receive(:perform_async).with(kind_of(Integer)).once.ordered.and_call_original
    expect(DistributionWorker).to receive(:perform_async).with(kind_of(Integer)).once.ordered.and_call_original
    expect(ActivityPub::DistributionWorker).to receive(:perform_async).with(kind_of(Integer)).once.ordered.and_call_original
    expect(Posting::Queries::ReviseContent).not_to receive(:call)

    post_quote

    expect(response).to have_http_status(:ok)
    expect(posted_status).to have_attributes(visibility: 'public', uri: be_present)
    expect(actor.reload.statuses_count).to eq(1)
    expect(posted_status.quote).to have_attributes(state: 'accepted', quoted_status_id: quoted_status.id, quoted_account_id: quoted_status.account_id,
                                                legacy: false, activity_uri: nil, approval_uri: nil)
    expect(posted_status.mentions.sole).to have_attributes(account_id: quoted_status.account_id, silent: true)
    expect(response.parsed_body).to include(mentions: [], quote: a_hash_including(state: 'accepted', quoted_status: a_hash_including(id: quoted_status.id.to_s)))
    expect(response.headers['X-RateLimit-Remaining']).to eq((RateLimiter::FAMILIES[:statuses][:limit] - 1).to_s)
    expect(ActivityPub::QuoteRequestWorker.jobs).to be_empty
  end

  it 'uses the same target and author snapshots for the separate acceptance check', :aggregate_failures do
    author_id = quoted_status.account_id
    Account.find(author_id).update!(display_name: 'Before authorization')
    checks = []
    observe_target_quote_checks do |target, allowed|
      checks << [target, target.account, allowed]
      next unless checks.length == 1

      StatusFixture.write_row(Status.find(target.id), quote_approval_policy: 0)
      Account.find(author_id).update!(display_name: 'After authorization')
    end

    post_quote

    expect(response).to have_http_status(:ok)
    expect(checks.map(&:last)).to eq([true, true])
    expect(checks.last.first).to equal(checks.first.first)
    expect(checks.last.second).to equal(checks.first.second)
    expect(response.parsed_body.dig(:quote, :quoted_status, :account, :display_name)).to eq('Before authorization')
    expect(quoted_status.reload.quote_approval_policy).to eq(0)
    expect(posted_status.quote).to be_accepted
  end

  it 'keeps the quote pending and dispatches the post when a concurrent block prevents acceptance', :aggregate_failures do
    checks = []
    observe_target_quote_checks do |target, allowed|
      checks << allowed
      case checks.length
      when 1
        insert_block(account_id: target.account_id, target_account_id: actor.id)
      when 2
        expect(ApplicationRecord.current_transaction).not_to be_open
        pending = Quote.find_by!(status_id: Status.account_feed_statuses(actor.id, limit: 2).sole.id)
        expect(pending).to be_pending
        expect(pending.status.uri).to be_present
        expect(pending.status.mentions.sole).to have_attributes(account_id: target.account_id, silent: true)
      end
    end
    expect(Quotes::Queries::UpdateQuote).not_to receive(:call)

    post_quote

    expect(checks).to eq([true, false])
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(quote: a_hash_including(state: 'pending'), mentions: [])
    expect(posted_status.quote).to be_pending
    expect(posted_status.mentions.sole).to have_attributes(account_id: quoted_status.account_id, silent: true)
    expect(quoted_status.reload.quotes_count).to eq(0)
    expect(TriggerWebhookWorker).to have_enqueued_sidekiq_job('status.updated', 'Status', posted_status.id)
    expect(LinkCrawlWorker).to have_enqueued_sidekiq_job(posted_status.id)
    expect(DistributionWorker).to have_enqueued_sidekiq_job(posted_status.id)
    expect(ActivityPub::DistributionWorker).to have_enqueued_sidekiq_job(posted_status.id)
    expect(ActivityPub::QuoteRequestWorker.jobs).to be_empty
  end

  it 'rejects an initially denied target just like a missing target without creating a post or quote', :aggregate_failures do
    quoted_status.quote_approval_policy = 0
    Posting::Revision.commit!(quoted_status)
    expect(Posting::Queries::InsertStatus).not_to receive(:call)
    expect(Quotes::Queries::InsertQuote).not_to receive(:call)

    post_quote
    denied = [response.status, response.parsed_body]
    post_quote((2**63) - 1)

    expect(response).to have_http_status(:not_found)
    expect(denied).to eq([404, response.parsed_body])
    expect(Status.kept_count_for_account(actor.id)).to eq(0)
  end

  it 'authorizes and quotes the original author rather than the booster', :aggregate_failures do
    boost = Fabricate(:status, reblog: quoted_status)
    Block.create!(account_id: boost.account_id, target_account_id: actor.id)
    checked_ids = []
    observe_target_quote_checks { |target, _| checked_ids << target.id }

    post_quote(boost.id)

    expect(response).to have_http_status(:ok)
    expect(checked_ids).to eq([quoted_status.id, quoted_status.id])
    expect(posted_status.quote).to have_attributes(state: 'accepted', quoted_status_id: quoted_status.id)
    expect(posted_status.mentions.sole).to have_attributes(account_id: quoted_status.account_id, silent: true)
    expect(response.parsed_body.dig(:quote, :quoted_status, :id)).to eq(quoted_status.id.to_s)
  end

  it 'creates an ordinary post if the boost loses its kept original after the requested row is read', :aggregate_failures do
    boost = Fabricate(:status, reblog: quoted_status)
    allow(StatusGraphQueries::FindStatus).to receive(:call).and_call_original
    expect(StatusGraphQueries::FindStatus).to receive(:call).with(anything, id: boost.id).once.and_wrap_original do |lookup, db, **binds|
      lookup.call(db, **binds).tap { quoted_status.discard! }
    end

    post_quote(boost.id)

    expect(response).to have_http_status(:ok)
    expect(posted_status.quote).to be_nil
    expect(posted_status.mentions).to be_empty
    expect(Status.find_including_discarded(quoted_status.id)).to be_discarded
  end

  it 'observes the author suspension committed after the requested status was read', :aggregate_failures do
    target = quoted_status
    allow(StatusGraphQueries::FindStatus).to receive(:call).and_call_original
    expect(StatusGraphQueries::FindStatus).to receive(:call).with(anything, id: target.id).once.and_wrap_original do |lookup, db, **binds|
      lookup.call(db, **binds).tap { AccountInterposition.suspend(target.account_id) }
    end

    post_quote

    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body[:error]).to eq(I18n.t('statuses.errors.quoted_status_not_found'))
    expect(Status.kept_count_for_account(actor.id)).to eq(0)
  end

  it 'does not retry a discarded requested boost or substitute its original', :aggregate_failures do
    boost = Fabricate(:status, reblog: quoted_status)
    boost.discard!
    allow(StatusGraphQueries::FindStatus).to receive(:call).and_call_original
    expect(StatusGraphQueries::FindStatus).to receive(:call).with(anything, id: boost.id).once.and_call_original
    expect(StatusGraphQueries::FindStatus).not_to receive(:call).with(anything, id: quoted_status.id)

    post_quote(boost.id)

    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body[:error]).to eq(I18n.t('statuses.errors.quoted_status_not_found'))
    expect(Status.kept_count_for_account(actor.id)).to eq(0)
  end

  it 'casts a noncanonical status ID before the lookup' do
    allow(StatusGraphQueries::FindStatus).to receive(:call).and_call_original
    expect(StatusGraphQueries::FindStatus).to receive(:call).with(anything, id: quoted_status.id).once.and_call_original

    post_quote("0#{quoted_status.id}")

    expect(response).to have_http_status(:ok)
    expect(posted_status.quote.quoted_status_id).to eq(quoted_status.id)
  end

  it 'does not authorize or create a status after the target read fails', :aggregate_failures do
    allow(StatusGraphQueries::FindStatus).to receive(:call).and_call_original
    expect(StatusGraphQueries::FindStatus).to receive(:call).with(anything, id: quoted_status.id).once.and_wrap_original do |lookup, db, **binds|
      lookup.call(db, **binds)
      raise IOError, 'quote target read result lost'
    end
    expect(Posting::Queries::InsertStatus).not_to receive(:call)
    expect(Quotes::Queries::InsertQuote).not_to receive(:call)

    expect { post_quote }.to raise_error(IOError, 'quote target read result lost')

    expect(Status.kept_count_for_account(actor.id)).to eq(0)
    expect(ActivityPub::DistributionWorker.jobs).to be_empty
  end

  it 'does not sample the outgoing block before the incoming predicate finishes', :aggregate_failures do
    pairs = []
    allow(Relationships::Blocks::Queries::ExistsPair).to receive(:call).and_wrap_original do |lookup, db, account_id:, target_account_id:|
      lookup.call(db, account_id:, target_account_id:).tap do
        next unless [account_id, target_account_id].sort == [actor.id, quoted_status.account_id].sort

        pairs << [account_id, target_account_id]
        insert_block(account_id: actor.id, target_account_id: quoted_status.account_id) if pairs.one?
      end
    end

    post_quote

    expect(pairs).to eq([[quoted_status.account_id, actor.id], [actor.id, quoted_status.account_id]])
    expect(response).to have_http_status(:not_found)
    expect(Status.kept_count_for_account(actor.id)).to eq(0)
  end

  it 'persists a quote with a poll and schedules expiry only after final save and dispatch', :aggregate_failures do
    allow(TriggerWebhookWorker).to receive(:perform_async).and_call_original
    expect(TriggerWebhookWorker).to receive(:perform_async).with('status.created', 'Status', kind_of(Integer)).once.ordered.and_wrap_original do |enqueue, event, model, id|
      stored = Status.find(id)
      expect(stored.quote).to be_pending
      expect(stored.poll).to have_attributes(id: stored.poll_id, options: %w(Yes No))
      enqueue.call(event, model, id)
    end
    expect(TriggerWebhookWorker).to receive(:perform_async).with('status.updated', 'Status', kind_of(Integer)).once.ordered.and_call_original
    expect(ActivityPub::DistributionWorker).to receive(:perform_async).with(kind_of(Integer)).once.ordered.and_call_original
    expect(PollExpirationNotifyWorker).to receive(:perform_at).once.ordered.and_wrap_original do |enqueue, expires_at, id|
      poll = Poll.find(id)
      expect(poll.status.quote).to be_accepted
      expect(poll.expires_at).to eq(expires_at)
      enqueue.call(expires_at, id)
    end

    post_quote(poll: { options: %w(Yes No), expires_in: '3600' })

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(poll: a_hash_including(id: posted_status.poll_id.to_s), quote: a_hash_including(state: 'accepted'))
    expect(PollExpirationNotifyWorker.jobs.pluck('args')).to eq([[posted_status.poll_id]])
  end

  it 'holds the final poll snapshot if the distribution hook inserts a poll later', :aggregate_failures do
    poll = nil
    expiry = 1.hour.from_now.floor(6)
    expect(PollExpirationNotifyWorker).not_to receive(:perform_at)
    expect(DistributionWorker).to receive(:perform_async).with(kind_of(Integer)).ordered.and_call_original
    expect(ActivityPub::DistributionWorker).to receive(:perform_async).with(kind_of(Integer)).ordered.and_wrap_original do |enqueue, id|
      enqueue.call(id)
      status = Status.find(id)
      expect(status.quote).to be_accepted
      poll = Fabricate(:poll, status:, account: actor, expires_at: expiry)
    end

    post_quote

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(poll: nil, quote: a_hash_including(state: 'accepted'))
    expect(posted_status.poll_id).to be_nil
    expect(posted_status.poll).to eq(poll)
    expect(PollExpirationNotifyWorker.jobs).to be_empty
  end

  it 'samples the counter only after acceptance commits and writes only its own changes', :aggregate_failures do
    stat = StatusFixture.counts(StatusStat.new(status: quoted_status), quotes_count: 2)
    checks = 0
    observe_target_quote_checks do |_, _|
      checks += 1
      StatusFixture.raw_counts(stat, quotes_count: 5) if checks == 2
    end
    allow(StatusGraphQueries::StatusStatForStatus).to receive(:call).and_call_original
    expect(StatusGraphQueries::StatusStatForStatus).to receive(:call).with(anything, status_id: quoted_status.id).once.and_wrap_original do |read, db, **binds|
      read.call(db, **binds).tap do |sample|
        expect(db.pg.transaction_status).to eq(PG::PQTRANS_IDLE)
        expect(sample).to have_attributes(quotes_count: 5, replies_count: 0)
        on_independent_connection('StatusGraphQueries::UpdateStatusStat') do |writer|
          pending = Quotes::Queries::QuoteByAccountAndQuotedStatus.call(writer, account_id: actor.id, quoted_status_id: quoted_status.id)
          expect(pending.state).to eq(1)
          StatusGraphQueries::UpdateStatusStat.call(writer, id: stat.id, quotes_count: 40, replies_count: 9,
                                                            favourites_count: 0, reblogs_count: 0, untrusted_favourites_count: 0, untrusted_reblogs_count: 0,
                                                            updated_at: sample.updated_at, write_quotes_count: true, write_replies_count: true,
                                                            write_favourites_count: false, write_reblogs_count: false, write_untrusted_favourites_count: false,
                                                            write_untrusted_reblogs_count: false, write_updated_at: false)
        end
      end
    end

    post_quote

    expect(response).to have_http_status(:ok)
    expect(checks).to eq(2)
    expect(stat.reload).to have_attributes(quotes_count: 6, replies_count: 9)
    expect(response.parsed_body.dig(:quote, :quoted_status)).to include(quotes_count: 6, replies_count: 0)
    expect(ActivityPub::DistributionWorker).to have_enqueued_sidekiq_job(posted_status.id)
  end

  it 'uses a loaded status stat snapshot for the counter without resampling it', :aggregate_failures do
    stat = StatusFixture.counts(StatusStat.new(status: quoted_status), quotes_count: 2)
    captured = []
    observe_target_quote_checks do |target, _|
      captured << target.status_stat
      StatusFixture.raw_counts(stat, quotes_count: 5) if captured.one?
    end
    allow(StatusGraphQueries::StatusStatForStatus).to receive(:call).and_call_original
    expect(StatusGraphQueries::StatusStatForStatus).to receive(:call).with(anything, status_id: quoted_status.id).once.and_call_original

    post_quote

    expect(response).to have_http_status(:ok)
    expect(captured.size).to eq(2)
    expect(captured.last).to equal(captured.first)
    expect(stat.reload.quotes_count).to eq(3)
  end

  it 'preserves validation-time counter clamps on the same typed write', :aggregate_failures do
    stat = StatusFixture.counts(StatusStat.new(status: quoted_status), quotes_count: 2)
    StatusFixture.raw_counts(stat, untrusted_favourites_count: -3)
    expect(StatusGraphQueries::UpdateStatusStat).to receive(:call).with(anything, hash_including(id: stat.id, quotes_count: 3, untrusted_favourites_count: 0,
                                                                                               write_untrusted_favourites_count: true)).once.and_call_original

    post_quote

    expect(response).to have_http_status(:ok)
    expect(stat.reload).to have_attributes(quotes_count: 3, untrusted_favourites_count: 0)
  end

  it 'does not run the counter callback on an acceptance that updates no row', :aggregate_failures do
    checks = []
    posted_id = nil
    allow(Rails.cache).to receive(:delete).and_call_original
    expect(Quotes::Queries::UpdateQuote).to receive(:call).once.and_call_original
    observe_target_quote_checks do |target, allowed|
      checks << allowed
      next unless checks.size == 2

      pending = Quote.find_by!(account_id: actor.id, quoted_status_id: target.id)
      posted_id = pending.status_id
      on_independent_connection('Quotes::Queries::DeleteQuote') do |db|
        expect(Quotes::Queries::DeleteQuote.call(db, id: pending.id)).to eq(1)
      end
    end

    post_quote

    expect(response).to have_http_status(:ok)
    expect(checks).to eq([true, true])
    expect(Quote.find_by(status_id: posted_id)).to be_nil
    expect(StatusStat.for_status(quoted_status.id)).to be_nil
    expect(Rails.cache).to have_received(:delete).with("v3:statuses/#{posted_id}").once
    expect(Rails.cache).to have_received(:delete).with("statuses/show:v3:statuses/#{posted_id}").once
  end

  it 'does not replay the write when cache invalidation fails after acceptance has committed', :aggregate_failures do
    allow(Rails.cache).to receive(:delete).and_call_original
    allow(Rails.cache).to receive(:delete).with(%r{\Av3:statuses/\d+\z}).and_raise(IOError, 'cache unavailable')
    expect(Posting::Queries::InsertStatus).to receive(:call).once.and_call_original
    expect(Quotes::Queries::UpdateQuote).to receive(:call).once.and_call_original

    expect { post_quote }.to raise_error(IOError, 'cache unavailable')

    expect(posted_status.quote).to be_accepted
    expect(quoted_status.reload.quotes_count).to eq(1)
    expect(TriggerWebhookWorker).to have_enqueued_sidekiq_job('status.created', 'Status', posted_status.id)
    expect(ActivityPub::DistributionWorker).not_to have_enqueued_sidekiq_job(posted_status.id)
  end

  it 'rolls back acceptance alone when the acceptance result is lost after the update', :aggregate_failures do
    allow(Rails.cache).to receive(:delete).and_call_original
    expect(Quotes::Queries::InsertQuote).to receive(:call).once.and_call_original
    expect(StatusGraphQueries::InsertStatusStat).not_to receive(:call)
    expect(Quotes::Queries::UpdateQuote).to receive(:call).once.and_wrap_original do |write, db, **binds|
      expect(db.pg.transaction_status).to eq(PG::PQTRANS_INTRANS)
      pending = Quote.find(binds.fetch(:id))
      expect(pending).to be_pending
      expect(pending.status.mentions.sole).to be_silent
      write.call(db, **binds)
      raise IOError, 'quote acceptance write result lost'
    end

    expect { post_quote }.to raise_error(IOError, 'quote acceptance write result lost')

    expect(posted_status.quote).to be_pending
    expect(posted_status.mentions.sole).to be_silent
    expect(StatusStat.for_status(quoted_status.id)).to be_nil
    expect_no_cache_invalidation_or_distribution
  end

  it 'keeps acceptance committed when the separate first counter insert loses its result', :aggregate_failures do
    allow(Rails.cache).to receive(:delete).and_call_original
    expect(Quotes::Queries::InsertQuote).to receive(:call).once.and_call_original
    expect(StatusGraphQueries::InsertStatusStat).to receive(:call).once.and_wrap_original do |write, db, **binds|
      expect(db.pg.transaction_status).to eq(PG::PQTRANS_INTRANS)
      expect(Quote.find_by!(quoted_status_id: quoted_status.id, account_id: actor.id)).to be_accepted
      expect(binds).to include(status_id: quoted_status.id, quotes_count: 1)
      write.call(db, **binds)
      raise IOError, 'quote counter insert result lost'
    end

    expect { post_quote }.to raise_error(IOError, 'quote counter insert result lost')

    expect(posted_status.quote).to be_accepted
    expect(posted_status.mentions.sole).to be_silent
    expect(StatusStat.for_status(quoted_status.id)).to be_nil
    expect_no_cache_invalidation_or_distribution
  end

  it 'does not turn a competing first counter insert into an upsert', :aggregate_failures do
    allow(Rails.cache).to receive(:delete).and_call_original
    inserting_competitor = false
    allow(StatusGraphQueries::InsertStatusStat).to receive(:call).and_wrap_original do |write, db, **binds|
      unless inserting_competitor
        inserting_competitor = true
        on_independent_connection('StatusGraphQueries::InsertStatusStat') do |writer|
          write.call(writer, **binds.merge(quotes_count: 9))
        end
      end
      write.call(db, **binds)
    end

    post_quote

    expect(inserting_competitor).to be(true)
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body).to include(error: 'Duplicate record')
    expect(posted_status.quote).to be_accepted
    expect(posted_status.mentions.sole).to be_silent
    expect(quoted_status.reload.quotes_count).to eq(9)
    expect_no_cache_invalidation_or_distribution
  end

  it 'does not replay acceptance when the counter sample is lost after the read', :aggregate_failures do
    stat = StatusFixture.counts(StatusStat.new(status: quoted_status), quotes_count: 2)
    allow(Rails.cache).to receive(:delete).and_call_original
    expect(Quotes::Queries::InsertQuote).to receive(:call).once.and_call_original
    expect(Quotes::Queries::UpdateQuote).to receive(:call).once.and_call_original
    allow(StatusGraphQueries::StatusStatForStatus).to receive(:call).and_call_original
    expect(StatusGraphQueries::StatusStatForStatus).to receive(:call).with(anything, status_id: quoted_status.id).once.and_wrap_original do |read, db, **binds|
      expect(db.pg.transaction_status).to eq(PG::PQTRANS_IDLE)
      read.call(db, **binds)
      raise IOError, 'stat read response lost'
    end

    expect { post_quote }.to raise_error(IOError, 'stat read response lost')

    expect(posted_status.quote).to be_accepted
    expect(posted_status.mentions.sole).to be_silent
    expect(stat.reload.quotes_count).to eq(2)
    expect_no_cache_invalidation_or_distribution
  end

  it 'keeps an active mention added after the pending quote commits', :aggregate_failures do
    author_id = quoted_status.account_id
    allow(TriggerWebhookWorker).to receive(:perform_async).and_call_original
    expect(TriggerWebhookWorker).to receive(:perform_async).with('status.created', 'Status', kind_of(Integer)).once.and_wrap_original do |enqueue, event, model, id|
      expect(Quote.find_by!(status_id: id)).to be_pending
      insert_mention(account_id: author_id, status_id: id)
      enqueue.call(event, model, id)
    end
    allow(StatusGraphQueries::InsertMention).to receive(:call).and_call_original
    expect(StatusGraphQueries::InsertMention).not_to receive(:call).with(anything, hash_including(silent: true))

    post_quote

    expect(response).to have_http_status(:ok)
    expect(posted_status.quote).to be_accepted
    expect(posted_status.mentions.sole).to have_attributes(account_id: author_id, silent: false)
    expect(response.parsed_body[:mentions]).to include(a_hash_including(id: author_id.to_s))
  end

  it 'preserves an active mention that wins the unique-index race after the silent access check', :aggregate_failures do
    expect(StatusGraphQueries::MentionExists).to receive(:call).once.and_wrap_original do |read, db, account_id:, status_id:, **binds|
      expect(db.pg.transaction_status).to eq(PG::PQTRANS_INTRANS)
      read.call(db, account_id:, status_id:, **binds).tap do |row|
        expect(row).to be(false)
        insert_mention(account_id:, status_id:)
      end
    end
    allow(StatusGraphQueries::InsertMention).to receive(:call).and_call_original
    expect(StatusGraphQueries::InsertMention).to receive(:call).with(anything, hash_including(silent: true)).once.and_call_original

    post_quote

    expect(response).to have_http_status(:ok)
    expect(posted_status.quote).to be_accepted
    expect(posted_status.mentions.sole).to have_attributes(account_id: quoted_status.account_id, silent: false)
    expect(ActivityPub::DistributionWorker).to have_enqueued_sidekiq_job(posted_status.id)
  end

  it 'rolls back silent access alone when the mention insert response is lost', :aggregate_failures do
    expect(Quotes::Queries::InsertQuote).to receive(:call).once.and_call_original
    expect(StatusGraphQueries::InsertMention).to receive(:call).once.and_wrap_original do |insert, db, **binds|
      expect(db.pg.transaction_status).to eq(PG::PQTRANS_INTRANS)
      expect(Quote.find_by!(status_id: binds.fetch(:status_id))).to be_pending
      insert.call(db, **binds)
      raise IOError, 'silent mention insert result lost'
    end

    expect { post_quote }.to raise_error(IOError, 'silent mention insert result lost')

    expect(posted_status.quote).to be_pending
    expect(posted_status.mentions).to be_empty
    expect(quoted_status.reload.quotes_count).to eq(0)
    expect(TriggerWebhookWorker).to have_enqueued_sidekiq_job('status.created', 'Status', posted_status.id)
    expect(ActivityPub::DistributionWorker).not_to have_enqueued_sidekiq_job(posted_status.id)
  end

  it 'removes a tag attached after pending creation and decrements its featured count', :aggregate_failures do
    tag = Fabricate(:tag, name: 'lateedge')
    featured = FeaturedTags.create!(actor, tag)
    allow(TriggerWebhookWorker).to receive(:perform_async).and_call_original
    expect(TriggerWebhookWorker).to receive(:perform_async).with('status.created', 'Status', kind_of(Integer)).once.and_wrap_original do |enqueue, event, model, id|
      expect(Quote.find_by!(status_id: id)).to be_pending
      status = Status.find(id)
      status.add_tag(tag)
      expect(FeaturedTags.increment_for(actor, [tag.id], status.created_at)).to eq(1)
      enqueue.call(event, model, id)
    end

    post_quote

    expect(response).to have_http_status(:ok)
    expect(posted_status.quote).to be_accepted
    expect(posted_status.tags).to be_empty
    expect(FeaturedTags.find!(actor, featured.id)).to have_attributes(statuses_count: 0, last_status_at: nil)
    expect(ActivityPub::DistributionWorker).to have_enqueued_sidekiq_job(posted_status.id)
  end

  it 'honors the already sampled empty tag set when another connection attaches a tag later', :aggregate_failures do
    tag = Fabricate(:tag, name: 'afterload')
    service = ProcessHashtagsService.new
    allow(ProcessHashtagsService).to receive(:new).and_return(service)
    expect(service).to receive(:call).with(kind_of(Status)).once.and_wrap_original do |reconcile, status|
      expect(status.tags).to be_empty
      on_independent_connection('StatusGraphQueries::AddStatusTag') do |db|
        StatusGraphQueries::AddStatusTag.call(db, status_id: status.id, tag_id: tag.id)
      end

      events = capture_notifications('sql.qsql') { reconcile.call(status) }
      expect(events.map { |event| event.payload[:label] }).not_to include('StatusGraphQueries::TagsForStatus', 'StatusGraphQueries::RemoveStatusTag')
      expect(status.tags).to be_empty
    end

    post_quote

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body[:tags]).to be_empty
    expect(posted_status.tags.map(&:id)).to eq([tag.id])
  end

  it 'loads an empty tag set once without inserting or deleting attachments', :aggregate_failures do
    service = ProcessHashtagsService.new
    allow(ProcessHashtagsService).to receive(:new).and_return(service)
    expect(service).to receive(:call).with(kind_of(Status)).once.and_wrap_original do |reconcile, status|
      events = capture_notifications('sql.qsql') { reconcile.call(status) }
      labels = events.map { |event| event.payload[:label] }
      expect(labels.count('StatusGraphQueries::TagsForStatus')).to eq(1)
      expect(labels).not_to include('StatusGraphQueries::AddStatusTag', 'StatusGraphQueries::RemoveStatusTag')
      expect(status.tags).to be_empty
    end

    post_quote

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body[:tags]).to be_empty
  end

  it 'retains hashtag reconciliation on rich quotes', :aggregate_failures do
    post_quote(status: 'Quote with a #quotednote', spoiler_text: 'Content warning')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body[:tags]).to contain_exactly(a_hash_including(name: 'quotednote'))
    expect(posted_status).to have_attributes(spoiler_text: 'Content warning')
    expect(posted_status.tags.map(&:name)).to eq(['quotednote'])
  end

  it 'skips empty scans on a new plain quote draft without any experiment headers', :aggregate_failures do
    expect(ProcessMentionsService).not_to receive(:new)
    expect(ProcessLinksService).not_to receive(:new)
    expect(Posting::Queries::InsertStatus).to receive(:call).once.and_call_original
    expect(Quotes::Queries::InsertQuote).to receive(:call).once.and_call_original

    post_quote

    expect(response).to have_http_status(:ok)
    expect(posted_status.quote).to be_accepted
    expect(posted_status.mentions.sole).to have_attributes(account_id: quoted_status.account_id, silent: true)
  end

  it 'preserves real mention and link processing on a rich quote', :aggregate_failures do
    mention = Fabricate(:user).account
    collection = Fabricate(:collection)
    url = ActivityPub::TagManager.instance.uri_for(collection)
    expect(ProcessMentionsService).to receive(:new).once.and_call_original
    expect(ProcessLinksService).to receive(:new).once.and_call_original

    post_quote(status: "Quote for @#{mention.username} with #{url}")

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body[:mentions]).to include(a_hash_including(id: mention.id.to_s))
    expect(posted_status.tagged_objects.map(&:object)).to contain_exactly(collection)
    expect(posted_status.quote).to be_accepted
  end

  it 'reads the application after authorization, not from the throttle snapshot', :aggregate_failures do
    application = Fabricate(:application)
    token.update!(application: application)
    changed = false
    observe_target_quote_checks do |_, allowed|
      next if changed || !allowed

      changed = application.update!(name: 'App renamed during quote authorization')
    end

    post_quote

    expect(changed).to be_truthy
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body[:application]).to include(name: 'App renamed during quote authorization')
    expect(posted_status.application_id).to eq(application.id)
    expect(posted_status.quote).to be_accepted
  end

  it 'uses effective private visibility for both the saved status and response', :aggregate_failures do
    user.update!(settings_attributes: { default_privacy: 'private' })

    post_quote

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body[:visibility]).to eq('private')
    expect(posted_status).to be_private_visibility
    expect(posted_status.quote).to be_accepted
    expect(posted_status.mentions.sole).to have_attributes(account_id: quoted_status.account_id, silent: true)
  end

  it 'keeps the explicitly mentioned quotee active in a direct quote with a mention safeguard', :aggregate_failures do
    quotee = Fabricate(:user).account
    target = Fabricate(:status, account: quotee, visibility: :public, quote_approval_policy: public_quote_policy)

    post_quote(target.id, status: "Private quote for @#{quotee.username}", visibility: 'direct', allowed_mentions: [quotee.id.to_s])

    expect(response).to have_http_status(:ok)
    expect(posted_status).to be_direct_visibility
    expect(posted_status.quote).to have_attributes(state: 'accepted', quoted_status_id: target.id)
    expect(posted_status.mentions.sole).to have_attributes(account_id: quotee.id, silent: false)
    expect(target.reload.quotes_count).to eq(1)
    expect(response.parsed_body[:mentions]).to contain_exactly(a_hash_including(id: quotee.id.to_s))
  end

  it 'does not create a direct quote when the quoted author was not mentioned', :aggregate_failures do
    expect(Posting::Queries::InsertStatus).not_to receive(:call)
    expect(Quotes::Queries::InsertQuote).not_to receive(:call)

    post_quote(visibility: 'direct')

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body[:error]).to include(I18n.t('statuses.errors.quoted_user_not_mentioned'))
    expect(Status.kept_count_for_account(actor.id)).to eq(0)
  end

  it 'rejects a quote when another post claims its upload after initial media validation', :aggregate_failures do
    upload = Fabricate(:media_attachment, account: actor)
    other_post = Fabricate(:status, account: actor)
    claim = nil
    query = StatusGraphQueries::UnattachedMediaForAccount
    allow(query).to receive(:call).and_wrap_original do |read, db, **binds|
      read.call(db, **binds).tap do |rows|
        next unless binds.fetch(:ids) == [upload.id] && claim.nil?

        expect(rows.sole.id).to eq(upload.id)
        on_independent_connection('MediaAttachmentQueries::SetStatus') do |writer|
          claim = MediaAttachmentQueries::SetStatus.call(writer, id: upload.id, value: other_post.id)
        end
      end
    end
    expect(Posting::Queries::InsertStatus).not_to receive(:call)
    expect(Quotes::Queries::InsertQuote).not_to receive(:call)

    post_quote(media_ids: [upload.id.to_s])

    expect(claim.status_id).to eq(other_post.id)
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body[:error]).to eq(I18n.t('media_attachments.validations.not_found', ids: upload.id))
    expect(Status.account_feed_statuses(actor.id, limit: 2)).to contain_exactly(other_post)
    expect(upload.reload.status_id).to eq(other_post.id)
    expect(quoted_status.reload.quotes_count).to eq(0)
  end

  it 'returns an uploaded attachment to the author when pending quote creation rolls back', :aggregate_failures do
    upload = Fabricate(:media_attachment, account: actor)
    expect(TriggerWebhookWorker).not_to receive(:perform_async)
    expect(Quotes::Queries::InsertQuote).to receive(:call).once.and_wrap_original do |write, db, **binds|
      expect(MediaAttachment.find(upload.id).status_id).to eq(binds.fetch(:status_id))
      write.call(db, **binds)
      raise IOError, 'pending quote result lost'
    end

    expect { post_quote(media_ids: [upload.id.to_s]) }.to raise_error(IOError, 'pending quote result lost')

    expect(upload.reload.status_id).to be_nil
    expect(Status.kept_count_for_account(actor.id)).to eq(0)
    expect(quoted_status.reload.quotes_count).to eq(0)
    expect(ActivityPub::DistributionWorker.jobs).to be_empty
  end

  it 'does not replay after the status insert result is lost', :aggregate_failures do
    expect(Posting::Queries::InsertStatus).to receive(:call).once.and_wrap_original do |insert, db, **binds|
      insert.call(db, **binds)
      raise IOError, 'status insert result lost'
    end
    expect(Quotes::Queries::InsertQuote).not_to receive(:call)

    expect do
      expect { post_quote }.to raise_error(IOError, 'status insert result lost')
    end.not_to change(Conversation, :count)

    expect(Status.kept_count_for_account(actor.id)).to eq(0)
    expect(quoted_status.reload.quotes_count).to eq(0)
  end

  it 'rolls back the same pending transaction when the quote insert result is lost', :aggregate_failures do
    expect(TriggerWebhookWorker).not_to receive(:perform_async)
    expect(Quotes::Queries::InsertQuote).to receive(:call).once.and_wrap_original do |insert, db, **binds|
      expect(db.pg.transaction_status).to eq(PG::PQTRANS_INTRANS)
      status = Status.find(binds.fetch(:status_id))
      expect(status.conversation).to have_attributes(parent_status_id: status.id, parent_account_id: actor.id)
      on_independent_connection do |reader|
        expect(StatusGraphQueries::FindStatus.call(reader, id: status.id)).to be_nil
      end
      insert.call(db, **binds)
      raise IOError, 'pending quote insert result lost'
    end

    limiter = RateLimiter.new(actor, family: :statuses)
    expect do
      expect { post_quote }.to raise_error(IOError, 'pending quote insert result lost')
    end.not_to change { [Conversation.count, Status.count, Quote.count, Mention.count, limiter.to_headers.fetch('X-RateLimit-Remaining')] }

    expect(Status.kept_count_for_account(actor.id)).to eq(0)
    expect(ActivityPub::DistributionWorker.jobs).to be_empty
  end

  it 'refreshes the same loaded author counter after committing a pending quote', :aggregate_failures do
    loaded_stats = nil
    expect(Quotes::Creation).to receive(:save_pending!).once.and_wrap_original do |create, status, target|
      loaded_stats = status.account.account_stat
      create.call(status, target).tap do
        expect(status.account.account_stat).to equal(loaded_stats)
      end
    end

    post_quote

    expect(response).to have_http_status(:ok)
    expect(loaded_stats.statuses_count).to eq(1)
    expect(actor.reload.statuses_count).to eq(1)
  end

  it 'does not restart an already committed quote after the URI write response is lost', :aggregate_failures do
    expect(Posting::Queries::InsertStatus).to receive(:call).once.and_call_original
    expect(Quotes::Queries::InsertQuote).to receive(:call).once.and_call_original
    expect(Posting::Queries::StoreUri).to receive(:call).once.and_wrap_original do |write, db, id:, uri:|
      expect(db.pg.transaction_status).to eq(PG::PQTRANS_IDLE)
      pending = Quote.find_by!(status_id: id)
      expect(pending).to be_pending
      expect(pending.status.uri).to be_nil
      expect(pending.status.mentions).to be_empty
      expect(pending.account.statuses_count).to eq(1)
      write.call(db, id:, uri:)
      raise IOError, 'quote URI write result lost'
    end

    expect { post_quote }.to raise_error(IOError, 'quote URI write result lost')

    expect(posted_status.uri).to be_present
    expect(posted_status.quote).to be_pending
    expect(posted_status.mentions).to be_empty
    expect(actor.reload.statuses_count).to eq(1)
    expect(TriggerWebhookWorker).to have_enqueued_sidekiq_job('status.created', 'Status', posted_status.id)
    expect(ActivityPub::DistributionWorker).not_to have_enqueued_sidekiq_job(posted_status.id)
  end

  it 'does not restart creation when the result of the committed pending phase is lost', :aggregate_failures do
    expect(Posting::Queries::InsertStatus).to receive(:call).once.and_call_original
    expect(Quotes::Queries::InsertQuote).to receive(:call).once.and_call_original
    expect(Quotes::Creation).to receive(:save_pending!).once.and_wrap_original do |create, status, target|
      create.call(status, target)
      raise IOError, 'pending phase result lost'
    end

    expect { post_quote }.to raise_error(IOError, 'pending phase result lost')

    expect(posted_status.uri).to be_present
    expect(posted_status.conversation.parent_status_id).to eq(posted_status.id)
    expect(posted_status.quote).to be_pending
    expect(posted_status.mentions).to be_empty
    expect(quoted_status.reload.quotes_count).to eq(0)
    expect(TriggerWebhookWorker).to have_enqueued_sidekiq_job('status.created', 'Status', posted_status.id)
    expect(ActivityPub::DistributionWorker).not_to have_enqueued_sidekiq_job(posted_status.id)
  end

  it 'leaves a federated target pending with a durable request URI and one request job', :aggregate_failures do
    remote = Fabricate(:status, account: Fabricate(:account, domain: 'example.com'), visibility: :public, quote_approval_policy: public_quote_policy)
    expect(Quotes::Queries::UpdateQuote).not_to receive(:call)

    post_quote(remote.id)

    expect(response).to have_http_status(:ok)
    expect(posted_status.quote).to have_attributes(state: 'pending', quoted_status_id: remote.id, approval_uri: nil, activity_uri: match(%r{/quote_requests/[^/]+\z}))
    expect(posted_status.mentions.sole).to have_attributes(account_id: remote.account_id, silent: true)
    expect(ActivityPub::QuoteRequestWorker).to have_enqueued_sidekiq_job(posted_status.quote.id)
    expect(ActivityPub::QuoteRequestWorker.jobs.size).to eq(1)
    expect(remote.reload.quotes_count).to eq(0)
  end

  it 'silently drops an already committed spam quote instead of leaving a visible post behind', :aggregate_failures do
    spam = 'qsql-quote-fixture-spam'
    redis.sadd('antispam:spammy_texts', spam)
    committed_id = nil
    allow(TriggerWebhookWorker).to receive(:perform_async).and_call_original
    expect(TriggerWebhookWorker).to receive(:perform_async).with('status.created', 'Status', kind_of(Integer)).once.and_wrap_original do |enqueue, event, model, id|
      committed_id = id
      expect(Quote.find_by!(status_id: id)).to be_pending
      enqueue.call(event, model, id)
    end
    expect(ActivityPub::DistributionWorker).not_to receive(:perform_async)
    expect(DistributionWorker).not_to receive(:perform_async)
    expect(LinkCrawlWorker).not_to receive(:perform_async)
    expect(TriggerWebhookWorker).not_to receive(:perform_async).with('status.updated', 'Status', kind_of(Integer))

    post_quote(status: spam)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body[:id]).not_to eq(committed_id.to_s)
    expect(Status.kept_count_for_account(actor.id)).to eq(0)
    expect(Quote.find_by(status_id: committed_id)).to be_nil
    expect(Mention.for_status(committed_id)).to be_empty
  end

  it 'returns the existing quote for the same idempotency key without replaying access, counters, or dispatch', :aggregate_failures do
    request_headers = headers.merge('Idempotency-Key' => 'quote-post-once')
    expect(Posting::Queries::InsertStatus).to receive(:call).once.and_call_original
    expect(Quotes::Queries::InsertQuote).to receive(:call).once.and_call_original
    expect(StatusGraphQueries::InsertMention).to receive(:call).once.and_call_original
    expect(ActivityPub::DistributionWorker).to receive(:perform_async).once.and_call_original

    post_quote(request_headers: request_headers)
    first_response = response.parsed_body
    post_quote(request_headers: request_headers, status: 'Different text under the same key')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: first_response[:id], quote: first_response[:quote])
    expect(posted_status.text).to eq('Fixture permitted quote')
    expect(posted_status.quote).to be_accepted
    expect(quoted_status.reload.quotes_count).to eq(1)
  end

  def post_quote(id = quoted_status.id, request_headers: headers, **params)
    params = { status: 'Fixture permitted quote', quoted_status_id: id.to_s }.merge(params)
    post '/api/v1/statuses', headers: request_headers, params: params, as: :json
  end

  def observe_target_quote_checks
    allow(Quotes::Policy).to receive(:new).and_wrap_original do |new_policy, viewer, record|
      policy = new_policy.call(viewer, record)
      if viewer&.id == actor.id && record.is_a?(Status) && record.id == quoted_status.id
        allow(policy).to receive(:quote?).and_wrap_original do |check|
          check.call.tap { |allowed| yield record, allowed }
        end
      end
      policy
    end
  end

  def on_independent_connection(*writes, &block)
    Qsql.direct_source.with(connection_owner: ApplicationRecord, allowed_writes: writes, &block)
  end

  def insert_block(account_id:, target_account_id:)
    now = Time.current.getutc.floor(6)
    on_independent_connection('Relationships::Blocks::Queries::Insert') do |db|
      Relationships::Blocks::Queries::Insert.call(db, account_id:, target_account_id:, uri: nil, created_at: now, updated_at: now)
    end
  end

  def insert_mention(account_id:, status_id:)
    now = Time.current.getutc.floor(6)
    on_independent_connection('StatusGraphQueries::InsertMention') do |db|
      StatusGraphQueries::InsertMention.call(db, account_id:, status_id:, silent: false, created_at: now, updated_at: now)
    end
  end

  def expect_no_cache_invalidation_or_distribution
    expect(Rails.cache).not_to have_received(:delete).with("v3:statuses/#{posted_status.id}")
    expect(Rails.cache).not_to have_received(:delete).with("statuses/show:v3:statuses/#{posted_status.id}")
    expect(ActivityPub::DistributionWorker).not_to have_enqueued_sidekiq_job(posted_status.id)
  end
end
