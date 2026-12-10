# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Local quote creation stock parity', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication'

  let(:scopes) { 'write:statuses' }
  let(:quoted_status) { Fabricate(:status, visibility: :public, quote_approval_policy: InteractionPolicy::POLICY_FLAGS[:public] << 16) }

  let(:quote_request_headers) { headers.merge('X-Qsql-Write' => '1') }

  before do
    allow(NativeStatusCreationQueries::InsertPlainStatus).to receive(:call).and_call_original
    allow(NativeStatusCreationQueries::InsertPendingQuote).to receive(:call).and_call_original
    allow(NativeStatusCreationQueries::RequestedQuoteStatus).to receive(:call).and_call_original
    allow(NativeStatusCreationQueries::QuoteTargetAccount).to receive(:call).and_call_original
  end

  def post_quote(id = quoted_status.id, request_headers: quote_request_headers, **params)
    params = { status: 'Fixture permitted quote', quoted_status_id: id.to_s }.merge(params)
    post '/api/v1/statuses', headers: request_headers, params: params, as: :json
  end

  def observe_target_quote_checks
    allow(StatusPolicy).to receive(:new).and_wrap_original do |new_policy, viewer, record|
      policy = new_policy.call(viewer, record)
      if viewer&.id == user.account_id && record.is_a?(Status) && record.id == quoted_status.id
        allow(policy).to receive(:quote?).and_wrap_original do |check|
          check.call.tap { |allowed| yield record, allowed, viewer }
        end
      end
      policy
    end
  end

  shared_examples 'committed quote creation' do |insert_count, target_read_count = 0|
    it 'inserts the pending quote and silent mention before acceptance, the counter, cache deletion, and distribution', :aggregate_failures do
      headers # Create the authenticated actor before installing the status webhook observer.
      quoted_status.status_stat.update!(quotes_count: 4)
      deleted_keys = []
      allow(Rails.cache).to receive(:delete).and_call_original
      allow(TriggerWebhookWorker).to receive(:perform_async).and_call_original
      expect(TriggerWebhookWorker).to receive(:perform_async).with('status.created', 'Status', kind_of(Integer)).ordered.and_wrap_original do |enqueue, event, model, id|
        Status.with_connection { |connection| expect(connection.transaction_open?).to be(false) }
        pending = Quote.find_by!(status_id: id)
        expect(pending).to be_pending
        expect(pending.status.conversation).to have_attributes(parent_status_id: id, parent_account_id: pending.account_id)
        expect(pending.status.uri).to be_nil
        expect(pending.status.mentions).to be_empty
        enqueue.call(event, model, id)
      end
      expect(Rails.cache).to receive(:delete).with(%r{\Av3:statuses/\d+\z}).ordered.and_wrap_original do |delete, key|
        expect(StatusStat.find_by!(status_id: quoted_status.id).quotes_count).to eq(5)
        deleted_keys << key
        delete.call(key)
      end
      expect(Rails.cache).to receive(:delete).with(%r{\Astatuses/show:v3:statuses/\d+\z}).ordered.and_wrap_original do |delete, key|
        deleted_keys << key
        delete.call(key)
      end
      expect(Antispam).to receive(:new).with(an_instance_of(Status)).ordered.and_call_original
      expect(LinkCrawlWorker).to receive(:perform_async).with(kind_of(Integer)).ordered.and_call_original
      expect(DistributionWorker).to receive(:perform_async).with(kind_of(Integer)).ordered.and_call_original
      expect(ActivityPub::DistributionWorker).to receive(:perform_async).with(kind_of(Integer)).ordered.and_call_original

      inside_silent_access = false
      allow_any_instance_of(Quote).to receive(:ensure_quoted_access).and_wrap_original do |check, **options|
        inside_silent_access = true
        check.call(**options)
      ensure
        inside_silent_access = false
      end
      typed_writes = %w(InsertRootConversation InsertPlainStatus LinkRootConversation InsertPendingQuote IncrementAccountStatusCount StoreLocalUri
                        QuoteSilentMentionExists InsertQuoteSilentMention AcceptPendingQuote UpdateQuoteTargetStat)
      writes = []
      subscriber = lambda do |event|
        statement = if event.name == 'sql.qsql'
                      label = event.payload[:label].to_s[/\ANativeStatusCreationQueries::(\w+)(?:\[|\z)/, 1]
                      label if typed_writes.include?(label)
                    elsif inside_silent_access && event.payload[:name] == 'Mention Exists?'
                      'Mention Exists?'
                    else
                      event.payload[:sql]&.match(/\A(?:INSERT INTO "(?:conversations|statuses|quotes|mentions|account_stats)"|UPDATE "(?:conversations|quotes|status_stats)"|UPDATE "statuses" SET "uri")/)&.to_s
                    end
        writes << statement if statement
      end
      ActiveSupport::Notifications.subscribed(subscriber, /\Asql\.(active_record|qsql)\z/) { post_quote }
      create_writes = if insert_count.positive?
                        %w(InsertRootConversation InsertPlainStatus LinkRootConversation InsertPendingQuote IncrementAccountStatusCount StoreLocalUri)
                      else
                        ['INSERT INTO "conversations"', 'INSERT INTO "statuses"', 'UPDATE "conversations"', 'INSERT INTO "quotes"', 'INSERT INTO "account_stats"', 'UPDATE "statuses" SET "uri"']
                      end

      silent_writes = insert_count.positive? ? %w(QuoteSilentMentionExists InsertQuoteSilentMention) : ['Mention Exists?', 'INSERT INTO "mentions"']
      acceptance_writes = insert_count.positive? ? %w(AcceptPendingQuote UpdateQuoteTargetStat) : ['UPDATE "quotes"', 'UPDATE "status_stats"']

      expect(writes).to eq(create_writes + silent_writes + acceptance_writes)
      expect(response).to have_http_status(:ok)
      status = user.account.statuses.sole
      expect(status).to have_attributes(visibility: 'public', uri: be_present)
      expect(user.account.reload.statuses_count).to eq(1)
      expect(status.quote).to have_attributes(state: 'accepted', quoted_status_id: quoted_status.id, quoted_account_id: quoted_status.account_id,
                                              legacy: false, activity_uri: nil, approval_uri: nil)
      expect(status.mentions.sole).to have_attributes(account_id: quoted_status.account_id, silent: true)
      expect(response.parsed_body).to include(mentions: [], quote: a_hash_including(state: 'accepted', quoted_status: a_hash_including(id: quoted_status.id.to_s)))
      expect(deleted_keys).to eq(["v3:statuses/#{status.id}", "statuses/show:v3:statuses/#{status.id}"])
      expect(response.headers['X-RateLimit-Remaining']).to eq((RateLimiter::FAMILIES[:statuses][:limit] - 1).to_s)
      expect(ActivityPub::QuoteRequestWorker).not_to have_enqueued_sidekiq_job(anything)
      expect(NativeStatusCreationQueries::InsertPlainStatus).to have_received(:call).exactly(insert_count).times
      expect(NativeStatusCreationQueries::RequestedQuoteStatus).to have_received(:call).with(anything, id: quoted_status.id).exactly(target_read_count).times
      expect(NativeStatusCreationQueries::QuoteTargetAccount).to have_received(:call).with(anything, id: quoted_status.account_id).exactly(target_read_count).times
    end

    it 'uses the same authorized target and author snapshots for the separate acceptance check', :aggregate_failures do
      author_id = quoted_status.account_id
      Account.where(id: author_id).update_all(display_name: 'Before authorization')
      checks = []
      observe_target_quote_checks do |target, allowed|
        checks << [target, target.account, allowed]
        next unless checks.one?

        Status.where(id: target.id).update_all(quote_approval_policy: 0)
        Account.where(id: author_id).update_all(display_name: 'After authorization')
      end

      post_quote

      expect(response).to have_http_status(:ok)
      expect(checks.map(&:last)).to eq([true, true])
      expect(checks.last.first).to equal(checks.first.first)
      expect(checks.last.second).to equal(checks.first.second)
      expect(response.parsed_body.dig(:quote, :quoted_status, :account, :display_name)).to eq('Before authorization')
      expect(quoted_status.reload.quote_approval_policy).to eq(0)
      expect(user.account.statuses.sole.quote).to be_accepted
      expect(NativeStatusCreationQueries::InsertPlainStatus).to have_received(:call).exactly(insert_count).times
      expect(NativeStatusCreationQueries::RequestedQuoteStatus).to have_received(:call).with(anything, id: quoted_status.id).exactly(target_read_count).times
    end

    it 'keeps the committed pending quote without dispatch when a concurrent block denies acceptance', :aggregate_failures do
      checks = []
      observe_target_quote_checks do |target, allowed|
        checks << allowed
        if checks.one?
          Block.create!(account_id: target.account_id, target_account_id: user.account_id)
        else
          Status.with_connection { |connection| expect(connection.transaction_open?).to be(false) }
          pending = Quote.find_by!(account_id: user.account_id, quoted_status_id: target.id)
          expect(pending).to be_pending
          expect(pending.status.uri).to be_present
          expect(pending.status.mentions.sole).to have_attributes(account_id: target.account_id, silent: true)
        end
      end

      post_quote

      expect(checks).to eq([true, false])
      # Stock rejects the later save for this block race, after the pending
      # quote and its silent mention have already committed.
      expect(response).to have_http_status(:unprocessable_content)
      status = user.account.statuses.sole
      expect(status.quote).to be_pending
      expect(status.mentions.sole).to have_attributes(account_id: quoted_status.account_id, silent: true)
      expect(quoted_status.reload.quotes_count).to eq(0)
      expect(NativeStatusCreationQueries::InsertPlainStatus).to have_received(:call).exactly(insert_count).times
      expect(NativeStatusCreationQueries::RequestedQuoteStatus).to have_received(:call).with(anything, id: quoted_status.id).exactly(target_read_count).times
      expect(ActivityPub::DistributionWorker).not_to have_enqueued_sidekiq_job(status.id)
    end

    it 'rejects an initially denied target just like a missing target, without creating a post', :aggregate_failures do
      quoted_status.update!(quote_approval_policy: 0)

      post_quote
      denied = [response.status, response.parsed_body]
      post_quote((2**63) - 1)

      expect(response).to have_http_status(:not_found)
      expect(denied).to eq([404, response.parsed_body])
      expect(user.account.statuses).to be_empty
      expect(Quote.where(account_id: user.account_id)).to be_empty
      expect(NativeStatusCreationQueries::InsertPlainStatus).not_to have_received(:call)
    end

    it 'retains the stock proper-target handling for a quote of a reblog', :aggregate_failures do
      reblog = Fabricate(:status, reblog: quoted_status)

      post_quote(reblog.id)

      expect(response).to have_http_status(:ok)
      status = user.account.statuses.sole
      expect(status.quote).to have_attributes(state: 'accepted', quoted_status_id: quoted_status.id)
      expect(status.mentions.sole).to have_attributes(account_id: quoted_status.account_id, silent: true)
      expect(response.parsed_body.dig(:quote, :quoted_status, :id)).to eq(quoted_status.id.to_s)
      expect(NativeStatusCreationQueries::InsertPlainStatus).not_to have_received(:call)
    end

    it 'does not replay the write when cache invalidation fails after acceptance has committed', :aggregate_failures do
      quoted_status
      allow(Rails.cache).to receive(:delete).and_call_original
      allow(Rails.cache).to receive(:delete).with(%r{\Av3:statuses/\d+\z}).and_raise(IOError, 'cache unavailable')

      expect { post_quote }.to raise_error(IOError, 'cache unavailable')

      status = user.account.statuses.sole
      expect(status.quote).to be_accepted
      expect(quoted_status.reload.quotes_count).to eq(1)
      expect(TriggerWebhookWorker).to have_enqueued_sidekiq_job('status.created', 'Status', status.id)
      expect(ActivityPub::DistributionWorker).not_to have_enqueued_sidekiq_job(status.id)
      expect(NativeStatusCreationQueries::InsertPlainStatus).to have_received(:call).exactly(insert_count).times
    end
  end

  shared_examples 'quote target disappearing after the requested boost lookup' do |typed|
    it 'creates an ordinary post when the boost no longer resolves to a kept original', :aggregate_failures do
      boost = Fabricate(:status, reblog: quoted_status)
      discard_original = -> { Status.where(id: quoted_status.id).update_all(deleted_at: Time.current) }

      if typed
        expect(NativeStatusCreationQueries::RequestedQuoteStatus).to receive(:call).with(anything, id: boost.id).once.and_wrap_original do |lookup, db, **binds|
          lookup.call(db, **binds).tap { discard_original.call }
        end
      else
        allow(Status).to receive(:find).and_call_original
        expect(Status).to receive(:find).with(boost.id.to_s).once.and_wrap_original do |lookup, id|
          lookup.call(id).tap { discard_original.call }
        end
      end

      post_quote(boost.id)

      expect(response).to have_http_status(:ok)
      status = user.account.statuses.sole
      expect(status.quote).to be_nil
      expect(status.mentions).to be_empty
      expect(Status.unscoped.find(quoted_status.id)).to be_discarded
    end
  end

  shared_examples 'quote association read boundaries' do |typed|
    it 'observes an author suspension committed after the requested status was read', :aggregate_failures do
      target = quoted_status
      suspend_author = -> { Account.where(id: target.account_id).update_all(suspended_at: Time.current) }

      if typed
        expect(NativeStatusCreationQueries::RequestedQuoteStatus).to receive(:call).with(anything, id: target.id).once.and_wrap_original do |lookup, db, **binds|
          lookup.call(db, **binds).tap { suspend_author.call }
        end
      else
        allow(Status).to receive(:find).and_call_original
        expect(Status).to receive(:find).with(target.id.to_s).once.and_wrap_original do |lookup, id|
          lookup.call(id).tap { suspend_author.call }
        end
      end

      post_quote

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body[:error]).to eq(I18n.t('statuses.errors.quoted_status_not_found'))
      expect(user.account.statuses).to be_empty
      expect(NativeStatusCreationQueries::QuoteTargetAccount).to have_received(:call).with(anything, id: target.account_id).exactly(typed ? 1 : 0).times
    end

    it 'does not schedule or render a poll inserted by the distribution hook', :aggregate_failures do
      headers
      quoted_status
      poll = nil
      expiry = 1.hour.from_now.floor(6)
      allow(PollExpirationNotifyWorker).to receive(:perform_at).and_call_original
      expect(DistributionWorker).to receive(:perform_async).with(kind_of(Integer)).ordered.and_call_original
      expect(ActivityPub::DistributionWorker).to receive(:perform_async).with(kind_of(Integer)).ordered.and_wrap_original do |enqueue, id|
        enqueue.call(id)
        status = Status.find(id)
        expect(status.quote).to be_accepted
        poll = Fabricate(:poll, status:, account: user.account, expires_at: expiry)
      end

      post_quote

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(poll: nil, quote: a_hash_including(state: 'accepted'))
      # A fresh instance sees the persisted row, but the request did not
      # schedule an expiry or use it for the response.
      status = user.account.statuses.sole
      expect(status.poll_id).to be_nil
      expect(status.poll).to eq(poll)
      expect(PollExpirationNotifyWorker).not_to have_received(:perform_at)
      expect(PollExpirationNotifyWorker.jobs).to be_empty
    end
  end

  shared_examples 'quote acceptance counter snapshot' do |typed, typed_write = false|
    it 'samples the counter after acceptance commits and saves only its own changes', :aggregate_failures do
      headers
      target = quoted_status
      stat = StatusStat.create!(status: target, quotes_count: 2)
      checks = 0
      samples = []
      writes = []
      committed_states = []
      request_thread = Thread.current
      actor_id = user.account_id
      target_id = target.id
      after_stat_read = lambda do |name, *, payload|
        next unless Thread.current == request_thread

        if payload[:label].to_s.match?(/\ANativeStatusCreationQueries::UpdateQuoteTargetStat(?:\[|\z)/)
          writes << :typed
        elsif name == 'sql.active_record' && payload[:sql].to_s.start_with?('UPDATE "status_stats"')
          writes << :stock
        end
        typed_read = payload[:label] == 'NativeStatusCreationQueries::ParentStatusStat'
        stock_read = name == 'sql.active_record' && payload[:name] == 'StatusStat Load'
        next unless typed_read || stock_read

        samples << (typed_read ? :typed : :stock)
        observed_state = Thread.new do
          StatusStat.with_connection do
            state = Quote.where(quoted_status_id: target_id, account_id: actor_id).pick(:state)
            StatusStat.where(id: stat.id).update_all(quotes_count: 40, replies_count: 9)
            state
          end
        end.value
        committed_states << observed_state
      end
      observe_target_quote_checks do |authorized_target, _|
        checks += 1
        if checks == 1
          allow(authorized_target).to receive(:increment_count!).with(:quotes_count).and_wrap_original do |increment, key|
            ActiveSupport::Notifications.subscribed(after_stat_read, /\Asql\.(active_record|qsql)\z/) { increment.call(key) }
          end
        elsif checks == 2
          # The pending quote and silent mention are already committed.
          stat.update_columns(quotes_count: 5)
        end
      end

      post_quote

      expect(response).to have_http_status(:ok)
      expect(checks).to eq(2)
      expect(samples).to eq([typed ? :typed : :stock])
      expect(writes).to eq([typed_write ? :typed : :stock])
      expect(committed_states).to eq(['accepted'])
      expect(stat.reload).to have_attributes(quotes_count: 6, replies_count: 9)
      expect(response.parsed_body.dig(:quote, :quoted_status)).to include(quotes_count: 6, replies_count: 0)
      expect(ActivityPub::DistributionWorker).to have_enqueued_sidekiq_job(user.account.statuses.sole.id)
    end
  end

  shared_examples 'quote acceptance after a concurrent delete' do |typed|
    it 'keeps cache deletion but does not run the counter callback for zero updated rows', :aggregate_failures do
      checks = 0
      posted_id = nil
      allow(Rails.cache).to receive(:delete).and_call_original
      observe_target_quote_checks do |target, _|
        checks += 1
        next unless checks == 2

        pending = Quote.find_by!(account_id: user.account_id, quoted_status_id: target.id)
        posted_id = pending.status_id
        Quote.where(id: pending.id).delete_all
      end

      events = capture_notifications('sql.qsql') { post_quote }
      labels = events.filter_map { |event| event.payload[:label] }

      expect(response).to have_http_status(:ok)
      expect(checks).to eq(2)
      expect(labels.grep(/\ANativeStatusCreationQueries::AcceptPendingQuote(?:\[|\z)/).size).to eq(typed ? 1 : 0)
      expect(Quote.where(status_id: posted_id)).to be_empty
      expect(StatusStat.where(status_id: quoted_status.id)).to be_empty
      expect(Rails.cache).to have_received(:delete).with("v3:statuses/#{posted_id}").once
      expect(Rails.cache).to have_received(:delete).with("statuses/show:v3:statuses/#{posted_id}").once
    end
  end

  shared_examples 'quote policy pair reads' do |typed|
    it 'does not sample the outgoing block before the incoming check finishes', :aggregate_failures do
      actor_id = user.account_id
      author_id = quoted_status.account_id
      request_thread = Thread.current
      reads = []
      observe = lambda do |*, payload|
        next unless Thread.current == request_thread

        if payload[:label] == 'NativeStatusCreationQueries::QuoteBlockingPair'
          reads << :typed
        elsif payload[:name] == 'Block Exists?' && payload[:binds].map(&:value_for_database).first(2).in?([[author_id, actor_id], [actor_id, author_id]])
          reads << :stock
        else
          next
        end
        next unless reads.one?

        Thread.new do
          Block.with_connection { Block.create!(account_id: actor_id, target_account_id: author_id) }
        end.value
      end

      ActiveSupport::Notifications.subscribed(observe, /\Asql\.(active_record|qsql)\z/) { post_quote }

      expect(reads).to eq(Array.new(2, typed ? :typed : :stock))
      expect(response).to have_http_status(:not_found)
      expect(user.account.statuses).to be_empty
    end

    it 'shares the stock cache within authorization but sees a new block at acceptance', :aggregate_failures do
      actor_id = user.account_id
      author_id = quoted_status.account_id
      checks = []
      allow(NativeStatusCreationQueries::QuoteBlockingPair).to receive(:call).and_call_original
      observe_target_quote_checks do |target, allowed, viewer|
        checks << allowed
        next unless checks.one?

        Thread.new do
          Block.with_connection { Block.create!(account_id: author_id, target_account_id: actor_id) }
        end.value

        # A stock predicate in this same request must still see the cached
        # negative result. The pending write invalidates it before acceptance.
        events = capture_notifications('sql.active_record') { expect(viewer.blocked_by?(target.account)).to be(false) }
        expect(events.any? { |event| event.payload[:name] == 'Block Exists?' && event.payload[:cached] }).to be(true)
      end

      Block.cache { post_quote }

      expect(checks).to eq([true, false])
      expect(response).to have_http_status(:unprocessable_content)
      status = user.account.statuses.sole
      expect(status.quote).to be_pending
      expect(status.mentions.sole).to be_silent
      expect(ActivityPub::DistributionWorker).not_to have_enqueued_sidekiq_job(status.id)
      expect(NativeStatusCreationQueries::QuoteBlockingPair).to have_received(:call).with(anything, account_id: author_id, target_account_id: actor_id, limit: 1).exactly(typed ? 2 : 0).times
      expect(NativeStatusCreationQueries::QuoteBlockingPair).to have_received(:call).with(anything, account_id: actor_id, target_account_id: author_id, limit: 1).exactly(typed ? 1 : 0).times
    end
  end

  shared_examples 'a preexisting active mention at silent access' do |typed|
    it 'keeps an active mention added after the pending quote commit', :aggregate_failures do
      headers
      author_id = quoted_status.account_id
      allow(NativeStatusCreationQueries::QuoteSilentMentionExists).to receive(:call).and_call_original
      expect(NativeStatusCreationQueries::InsertQuoteSilentMention).not_to receive(:call)
      allow(TriggerWebhookWorker).to receive(:perform_async).and_call_original
      expect(TriggerWebhookWorker).to receive(:perform_async).with('status.created', 'Status', kind_of(Integer)).once.and_wrap_original do |enqueue, event, model, id|
        expect(Quote.find_by!(status_id: id)).to be_pending
        Mention.create!(status_id: id, account_id: author_id, silent: false)
        enqueue.call(event, model, id)
      end

      post_quote

      expect(response).to have_http_status(:ok)
      status = user.account.statuses.sole
      expect(status.quote).to be_accepted
      expect(status.mentions.sole).to have_attributes(account_id: author_id, silent: false)
      expect(response.parsed_body[:mentions]).to contain_exactly(a_hash_including(id: author_id.to_s))
      expect(NativeStatusCreationQueries::QuoteSilentMentionExists).to have_received(:call).with(anything, account_id: author_id, status_id: status.id, limit: 1).exactly(typed ? 1 : 0).times
    end
  end

  shared_examples 'quote hashtag reconciliation' do
    it 'removes a tag attached after the pending quote commit and decrements its featured count', :aggregate_failures do
      headers
      quoted_status # Create the target before observing the new quote's webhook.
      tag = Fabricate(:tag, name: 'lateedge')
      featured = FeaturedTags.create!(user.account, tag)
      allow(TriggerWebhookWorker).to receive(:perform_async).and_call_original
      expect(TriggerWebhookWorker).to receive(:perform_async).with('status.created', 'Status', kind_of(Integer)).once.and_wrap_original do |enqueue, event, model, id|
        expect(Quote.find_by!(status_id: id)).to be_pending
        status = Status.find(id)
        status.tags << tag
        expect(FeaturedTags.increment_for(user.account, [tag.id], status.created_at)).to eq(1)
        enqueue.call(event, model, id)
      end

      post_quote

      expect(response).to have_http_status(:ok)
      status = user.account.statuses.sole
      expect(status.quote).to be_accepted
      expect(status.tags).to be_empty
      expect(FeaturedTags.find!(user.account, featured.id)).to have_attributes(statuses_count: 0, last_status_at: nil)
      expect(ActivityPub::DistributionWorker).to have_enqueued_sidekiq_job(status.id)
    end

    it 'honors a cached empty tag load when another connection attaches a tag later', :aggregate_failures do
      headers
      tag_id = Fabricate(:tag, name: 'afterload').id
      service = ProcessHashtagsService.new
      allow(ProcessHashtagsService).to receive(:new).and_return(service)
      expect(service).to receive(:call).once.and_wrap_original do |reconcile, status, **options|
        status_id = status.id
        Tag.cache do
          expect(Status.find(status_id).tags.to_a).to be_empty
          Thread.new do
            Status.with_connection { Status.find(status_id).tags << Tag.find(tag_id) }
          end.value

          events = capture_notifications('sql.active_record') { reconcile.call(status, **options) }
          expect(events).to include(have_attributes(payload: a_hash_including(name: 'Tag Load', cached: true)))
          expect(status.association(:tags)).to be_loaded
          expect(status.association(:tags).target).to be_empty
        end
      end

      post_quote

      expect(response).to have_http_status(:ok)
      expect(Tag.uncached { user.account.statuses.sole.tags.map(&:id) }).to eq([tag_id])
    end
  end

  context 'with the experiments disabled' do
    around do |example|
      ClimateControl.modify(QSQL_WRITE_EXPERIMENT: nil, QSQL_QUOTE_TARGET_EXPERIMENT: nil) { example.run }
    end

    include_examples 'committed quote creation', 0
    include_examples 'quote target disappearing after the requested boost lookup', false
    include_examples 'quote association read boundaries', false
    include_examples 'quote acceptance counter snapshot', false
    include_examples 'quote acceptance after a concurrent delete', false
    include_examples 'quote policy pair reads', false
    include_examples 'a preexisting active mention at silent access', false
    include_examples 'quote hashtag reconciliation'

    it 'keeps the stock target lookup even with the request header alone' do
      post_quote(request_headers: headers.merge('X-Qsql-Quote-Target' => '1'))

      expect(response).to have_http_status(:ok)
      expect(NativeStatusCreationQueries::RequestedQuoteStatus).not_to have_received(:call)
    end
  end

  context 'with only the typed insert enabled' do
    around do |example|
      ClimateControl.modify(QSQL_WRITE_EXPERIMENT: '1', QSQL_QUOTE_TARGET_EXPERIMENT: nil) { example.run }
    end

    include_examples 'committed quote creation', 1
    include_examples 'a preexisting active mention at silent access', true
    include_examples 'quote acceptance counter snapshot', false, true
    include_examples 'quote acceptance after a concurrent delete', true
    include_examples 'quote hashtag reconciliation'

    it 'keeps the stock tag load and skips only empty-to-empty reconciliation', :aggregate_failures do
      headers
      quoted_status
      service = ProcessHashtagsService.new
      allow(ProcessHashtagsService).to receive(:new).and_return(service)
      allow(Tag).to receive(:find_or_create_by_names).and_call_original
      checkouts = 0
      observing = false
      allow(Tag.connection_pool).to receive(:checkout).and_wrap_original do |checkout, *args|
        checkouts += 1 if observing
        checkout.call(*args)
      end
      expect(service).to receive(:call).with(kind_of(Status), quote_reconciliation: true).once.and_wrap_original do |reconcile, status, **options|
        observing = true
        events = capture_notifications('sql.active_record') { reconcile.call(status, **options) }
        expect(events.count { |event| event.payload[:name] == 'Tag Load' && event.payload[:sql].include?('statuses_tags') }).to eq(1)
        expect(status.association(:tags)).to be_loaded
        expect(status.association(:tags).target).to be_empty
      ensure
        observing = false
      end

      post_quote

      expect(response).to have_http_status(:ok)
      expect(checkouts).to be <= 1
      expect(Tag).not_to have_received(:find_or_create_by_names).with([])
      expect(response.parsed_body[:tags]).to be_empty
    end

    it 'keeps stock hashtag reconciliation for quote requests with hashtags', :aggregate_failures do
      post_quote(status: 'Fixture permitted quote #quotednote')

      expect(response).to have_http_status(:ok)
      expect(NativeStatusCreationQueries::InsertPendingQuote).not_to have_received(:call)
      expect(user.account.statuses.sole.tags.map(&:name)).to eq(['quotednote'])
    end

    it 'rolls back acceptance alone when the typed acceptance update result is lost', :aggregate_failures do
      headers
      quoted_status
      attempts = []
      query = NativeStatusCreationQueries::AcceptPendingQuote
      [query.variant, query.variant(:updated_at)].each do |statement|
        allow(statement).to receive(:call).and_wrap_original do |write, db, **binds|
          attempts << binds.fetch(:id)
          expect(db.pg.transaction_status).to eq(PG::PQTRANS_INTRANS)
          pending = Quote.find(binds.fetch(:id))
          expect(pending).to be_pending
          expect(pending.status.mentions.sole).to be_silent
          write.call(db, **binds)
          raise IOError, 'quote acceptance write result lost'
        end
      end
      allow(Rails.cache).to receive(:delete).and_call_original
      expect(Quote).to receive(:create).once.and_call_original
      expect(NativeStatusCreationQueries::InsertQuoteTargetStat.variant).not_to receive(:call)

      expect { post_quote }.to raise_error(IOError, 'quote acceptance write result lost')

      status = user.account.statuses.sole
      expect(attempts).to eq([status.quote.id])
      expect(status.quote).to be_pending
      expect(status.mentions.sole).to be_silent
      expect(StatusStat.where(status_id: quoted_status.id)).to be_empty
      expect(Rails.cache).not_to have_received(:delete).with("v3:statuses/#{status.id}")
      expect(Rails.cache).not_to have_received(:delete).with("statuses/show:v3:statuses/#{status.id}")
      expect(ActivityPub::DistributionWorker).not_to have_enqueued_sidekiq_job(status.id)
    end

    it 'leaves acceptance committed when the separate typed first counter insert fails after execution', :aggregate_failures do
      headers
      quoted_status
      allow(Rails.cache).to receive(:delete).and_call_original
      expect(Quote).to receive(:create).once.and_call_original
      expect(NativeStatusCreationQueries::InsertQuoteTargetStat.variant).to receive(:call).once.and_wrap_original do |write, db, **binds|
        expect(db.pg.transaction_status).to eq(PG::PQTRANS_INTRANS)
        expect(Quote.find_by!(quoted_status_id: quoted_status.id, account_id: user.account_id)).to be_accepted
        expect(binds).to include(status_id: quoted_status.id, quotes_count: 1)
        write.call(db, **binds)
        raise IOError, 'quote counter insert result lost'
      end

      expect { post_quote }.to raise_error(IOError, 'quote counter insert result lost')

      status = user.account.statuses.sole
      expect(status.quote).to be_accepted
      expect(status.mentions.sole).to be_silent
      expect(StatusStat.where(status_id: quoted_status.id)).to be_empty
      expect(Rails.cache).not_to have_received(:delete).with("v3:statuses/#{status.id}")
      expect(Rails.cache).not_to have_received(:delete).with("statuses/show:v3:statuses/#{status.id}")
      expect(ActivityPub::DistributionWorker).not_to have_enqueued_sidekiq_job(status.id)
    end

    it 'leaves a counter update with validation-time clamps on Rails', :aggregate_failures do
      stat = StatusStat.create!(status: quoted_status, quotes_count: 2)
      stat.update_columns(untrusted_favourites_count: -3)

      events = capture_notifications('sql.qsql') { post_quote }
      labels = events.filter_map { |event| event.payload[:label] }

      expect(response).to have_http_status(:ok)
      expect(labels.grep(/\ANativeStatusCreationQueries::AcceptPendingQuote(?:\[|\z)/).size).to eq(1)
      expect(labels.grep(/\ANativeStatusCreationQueries::UpdateQuoteTargetStat(?:\[|\z)/)).to be_empty
      expect(stat.reload).to have_attributes(quotes_count: 3, untrusted_favourites_count: 0)
    end

    it 'does not turn a competing first counter insert into an upsert', :aggregate_failures do
      quoted_status
      allow(Rails.cache).to receive(:delete).and_call_original
      expect(NativeStatusCreationQueries::InsertQuoteTargetStat.variant).to receive(:call).once.and_wrap_original do |write, db, **binds|
        Thread.new do
          StatusStat.with_connection { StatusStat.create!(status_id: binds.fetch(:status_id), quotes_count: 9) }
        end.value
        write.call(db, **binds)
      end

      post_quote

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body).to include(error: 'Duplicate record')
      status = user.account.statuses.sole
      expect(status.quote).to be_accepted
      expect(status.mentions.sole).to be_silent
      expect(quoted_status.reload.quotes_count).to eq(9)
      expect(Rails.cache).not_to have_received(:delete).with("v3:statuses/#{status.id}")
      expect(Rails.cache).not_to have_received(:delete).with("statuses/show:v3:statuses/#{status.id}")
      expect(ActivityPub::DistributionWorker).not_to have_enqueued_sidekiq_job(status.id)
    end

    it 'rescues the real unique-index race after the typed silent-access check', :aggregate_failures do
      expect(NativeStatusCreationQueries::QuoteSilentMentionExists).to receive(:call).once.and_wrap_original do |read, db, **binds|
        expect(db.pg.transaction_status).to eq(PG::PQTRANS_INTRANS)
        account_id = binds.fetch(:account_id)
        status_id = binds.fetch(:status_id)
        read.call(db, **binds).tap do |rows|
          expect(rows).to be_empty
          Thread.new do
            Mention.with_connection { Mention.create!(account_id:, status_id:, silent: false) }
          end.value
        end
      end
      expect(NativeStatusCreationQueries::InsertQuoteSilentMention).to receive(:call).once.and_call_original

      post_quote

      expect(response).to have_http_status(:ok)
      status = user.account.statuses.sole
      expect(status.quote).to be_accepted
      expect(status.mentions.sole).to have_attributes(account_id: quoted_status.account_id, silent: false)
      expect(ActivityPub::DistributionWorker).to have_enqueued_sidekiq_job(status.id)
    end

    it 'rolls back the silent access alone when the typed mention insert result is lost', :aggregate_failures do
      headers
      quoted_status
      expect(Quote).to receive(:create).once.and_call_original
      expect(NativeStatusCreationQueries::InsertQuoteSilentMention).to receive(:call).once.and_wrap_original do |insert, db, **binds|
        expect(db.pg.transaction_status).to eq(PG::PQTRANS_INTRANS)
        expect(Quote.find_by!(status_id: binds.fetch(:status_id))).to be_pending
        insert.call(db, **binds)
        raise IOError, 'silent mention insert result lost'
      end

      expect { post_quote }.to raise_error(IOError, 'silent mention insert result lost')

      status = user.account.statuses.sole
      expect(status.uri).to be_present
      expect(status.quote).to be_pending
      expect(status.mentions).to be_empty
      expect(quoted_status.reload.quotes_count).to eq(0)
      expect(TriggerWebhookWorker).to have_enqueued_sidekiq_job('status.created', 'Status', status.id)
      expect(ActivityPub::DistributionWorker).not_to have_enqueued_sidekiq_job(status.id)
    end

    it 'does not lease Rails solely to classify the quote response write diagnostic' do
      expect_any_instance_of(Api::V1::StatusesController).to receive(:native_write_rejection).with(lease_connection: false).and_call_original

      post_quote

      expect(response).to have_http_status(:ok)
    end

    it 'skips empty text scans only on the opted-in plain quote draft', :aggregate_failures do
      expect(ProcessMentionsService).not_to receive(:new)
      expect(ProcessLinksService).not_to receive(:new)

      post_quote

      expect(response).to have_http_status(:ok)
      quote = user.account.statuses.sole.quote
      expect(quote).to be_accepted
      expect(quote.status.mentions.sole).to have_attributes(account_id: quoted_status.account_id, silent: true)
    end

    it 'keeps mention and link processing on a rich quote', :aggregate_failures do
      expect(ProcessMentionsService).to receive(:new).once.and_call_original
      expect(ProcessLinksService).to receive(:new).once.and_call_original
      mention = Fabricate(:user).account

      post_quote(status: "Quote for @#{mention.username}")

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body[:mentions]).to include(a_hash_including(id: mention.id.to_s))
      expect(user.account.statuses.sole.quote).to be_accepted
    end

    it 'reads the application after quote authorization, not from the throttle snapshot', :aggregate_failures do
      application = Fabricate(:application)
      token.update!(application:)
      allow(HomeTimelineDatabase).to receive(:quote_application_reader_available?).and_return(true)
      allow(HomeTimelineDatabase).to receive(:with).and_call_original
      allow(HomeTimelineDatabase).to receive(:with).with(connection_owner: Doorkeeper::Application) do |**options, &block|
        Qsql.direct_source.with(**options, &block)
      end
      changed = false
      observe_target_quote_checks do |_, allowed|
        next if changed || !allowed

        changed = Thread.new do
          Doorkeeper::Application.with_connection do
            Doorkeeper::Application.where(id: application.id).update_all(name: 'App renamed during quote authorization') == 1
          end
        end.value
      end
      expect(NativeApiAuthQueries::FindApplication.variant).to receive(:compile!).once.and_call_original

      post_quote

      expect(changed).to be(true)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body[:application]).to include(name: 'App renamed during quote authorization')
      expect(user.account.statuses.sole.quote).to be_accepted
    end

    it 'keeps the stock application read when the direct reader is unavailable', :aggregate_failures do
      token.update!(application: Fabricate(:application))
      allow(HomeTimelineDatabase).to receive(:quote_application_reader_available?).and_return(false)
      expect(NativeApiAuthQueries::FindApplication.variant).not_to receive(:compile!)

      post_quote

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body[:application]).to include(name: token.application.name)
      expect(user.account.statuses.sole.quote).to be_accepted
    end

    it 'keeps the stock insert without the request opt-in' do
      post_quote(request_headers: headers)

      expect(response).to have_http_status(:ok)
      expect(user.account.statuses.sole.quote).to be_accepted
      expect(NativeStatusCreationQueries::InsertPlainStatus).not_to have_received(:call)
      expect(NativeStatusCreationQueries::InsertPendingQuote).not_to have_received(:call)
    end

    it 'keeps a quote with effective private visibility on the stock insert', :aggregate_failures do
      user.update!(settings_attributes: { default_privacy: 'private' })

      post_quote

      expect(response).to have_http_status(:ok)
      status = user.account.statuses.sole
      expect(status).to be_private_visibility
      expect(status.quote).to be_accepted
      expect(status.mentions.sole).to have_attributes(account_id: quoted_status.account_id, silent: true)
      expect(NativeStatusCreationQueries::InsertPlainStatus).not_to have_received(:call)
      expect(NativeStatusCreationQueries::InsertPendingQuote).not_to have_received(:call)
    end

    it 'keeps an explicitly mentioned quotee active in a direct quote with a mention safeguard', :aggregate_failures do
      quotee = Fabricate(:user).account
      target = Fabricate(:status, account: quotee, visibility: :public, quote_approval_policy: InteractionPolicy::POLICY_FLAGS[:public] << 16)

      post_quote(target.id, status: "Private quote for @#{quotee.username}", visibility: 'direct', allowed_mentions: [quotee.id.to_s])

      expect(response).to have_http_status(:ok)
      status = user.account.statuses.sole
      expect(status).to be_direct_visibility
      expect(status.quote).to have_attributes(state: 'accepted', quoted_status_id: target.id)
      expect(status.mentions.sole).to have_attributes(account_id: quotee.id, silent: false)
      expect(target.reload.quotes_count).to eq(1)
      expect(response.parsed_body[:mentions]).to contain_exactly(a_hash_including(id: quotee.id.to_s))
      expect(NativeStatusCreationQueries::InsertPlainStatus).not_to have_received(:call)
    end

    it 'does not fall back after the typed status insert has been issued', :aggregate_failures do
      quoted_status
      expect(Quote).to receive(:create).once.and_call_original
      expect(NativeStatusCreationQueries::InsertPlainStatus).to receive(:call).once.and_wrap_original do |insert, db, **binds|
        insert.call(db, **binds)
        raise IOError, 'status insert result lost'
      end

      expect do
        expect { post_quote }.to raise_error(IOError, 'status insert result lost')
      end.not_to change(Conversation, :count)

      expect(user.account.statuses).to be_empty
      expect(Quote.where(account_id: user.account_id)).to be_empty
      expect(quoted_status.reload.quotes_count).to eq(0)
    end

    it 'rolls back the same pending-create transaction when the typed quote insert fails after execution', :aggregate_failures do
      headers
      quoted_status
      allow(TriggerWebhookWorker).to receive(:perform_async).and_call_original
      expect(Quote).to receive(:create).once.and_call_original
      expect(NativeStatusCreationQueries::InsertPendingQuote).to receive(:call).once.and_wrap_original do |insert, db, **binds|
        expect(db.pg.transaction_status).to eq(PG::PQTRANS_INTRANS)
        # Before this INSERT, the same lease already sees the status and its
        # linked root; neither is committed yet.
        status = Status.find(binds.fetch(:status_id))
        expect(status.conversation).to have_attributes(parent_status_id: status.id, parent_account_id: user.account_id)
        insert.call(db, **binds)
        raise IOError, 'pending quote insert result lost'
      end

      limiter = RateLimiter.new(user.account, family: :statuses)
      expect do
        expect { post_quote }.to raise_error(IOError, 'pending quote insert result lost')
      end.not_to change { [Conversation.count, Status.count, Quote.count, Mention.count, limiter.to_headers.fetch('X-RateLimit-Remaining')] }

      expect(user.account.statuses).to be_empty
      expect(TriggerWebhookWorker).not_to have_received(:perform_async).with('status.created', 'Status', kind_of(Integer))
      expect(ActivityPub::DistributionWorker.jobs).to be_empty
    end

    it 'keeps the stock counter upsert and refresh when the author stat is loaded', :aggregate_failures do
      loaded_stats = nil
      expect(NativeStatusCreationQueries::IncrementAccountStatusCount).not_to receive(:call)
      expect(NativeStatusCreationQueries::StoreLocalUri).to receive(:call).once.and_call_original
      expect(Quote).to receive(:create).once.and_wrap_original do |create, **attributes|
        loaded_stats = attributes.fetch(:status).account.account_stat
        create.call(**attributes)
      end

      post_quote

      expect(response).to have_http_status(:ok)
      expect(loaded_stats.statuses_count).to eq(1)
      expect(user.account.reload.statuses_count).to eq(1)
    end

    it 'does not restart a committed quote when the typed URI write result is lost', :aggregate_failures do
      headers
      quoted_status
      expect(Quote).to receive(:create).once.and_call_original
      expect(NativeStatusCreationQueries::StoreLocalUri).to receive(:call).once.and_wrap_original do |write, db, id:, uri:|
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

      status = user.account.statuses.sole
      expect(status.uri).to be_present
      expect(status.quote).to be_pending
      expect(status.mentions).to be_empty
      expect(user.account.reload.statuses_count).to eq(1)
      expect(TriggerWebhookWorker).to have_enqueued_sidekiq_job('status.created', 'Status', status.id)
      expect(ActivityPub::DistributionWorker).not_to have_enqueued_sidekiq_job(status.id)
    end

    it 'does not restart creation when the pending commit result is lost', :aggregate_failures do
      quoted_status
      expect(Quote).to receive(:create).once.and_wrap_original do |create, **attributes|
        create.call(**attributes)
        raise IOError, 'pending commit result lost'
      end

      expect { post_quote }.to raise_error(IOError, 'pending commit result lost')

      status = user.account.statuses.sole
      expect(status.uri).to be_present
      expect(status.conversation.parent_status_id).to eq(status.id)
      expect(status.quote).to be_pending
      expect(status.mentions).to be_empty
      expect(quoted_status.reload.quotes_count).to eq(0)
      expect(TriggerWebhookWorker).to have_enqueued_sidekiq_job('status.created', 'Status', status.id)
      expect(ActivityPub::DistributionWorker).not_to have_enqueued_sidekiq_job(status.id)
      expect(NativeStatusCreationQueries::InsertPlainStatus).to have_received(:call).once
    end
  end

  context 'with ordinary quote creation enabled by default' do
    before do
      allow(HomeTimelineDatabase).to receive_messages(default_quote_creation_available?: true, status_creation_reader_available?: true)
    end

    it 'uses the typed target and stock authorization without experiment headers', :aggregate_failures do
      checks = []
      observe_target_quote_checks { |_, allowed| checks << allowed }

      post_quote(request_headers: headers)

      expect(response).to have_http_status(:ok)
      expect(checks).to eq([true, true])
      expect(NativeStatusCreationQueries::RequestedQuoteStatus).to have_received(:call).with(anything, id: quoted_status.id).once
      expect(user.account.statuses.sole.quote).to be_accepted
    end

    it 'leaves extra parameters on the stock quote path', :aggregate_failures do
      post_quote(request_headers: headers, spoiler_text: 'Content warning')

      expect(response).to have_http_status(:ok)
      expect(NativeStatusCreationQueries::RequestedQuoteStatus).not_to have_received(:call)
      expect(user.account.statuses.sole).to have_attributes(spoiler_text: 'Content warning')
    end
  end

  context 'with only the typed quote target enabled' do
    let(:quote_request_headers) { headers.merge('X-Qsql-Quote-Target' => '1') }

    around do |example|
      ClimateControl.modify(QSQL_WRITE_EXPERIMENT: nil, QSQL_QUOTE_TARGET_EXPERIMENT: '1') { example.run }
    end

    before do
      # Exercise the typed reads on the test database, not a separate pool.
      allow(HomeTimelineDatabase).to receive(:status_creation_reader_available?).and_call_original
      allow(HomeTimelineDatabase).to receive(:status_creation_reader_available?).with(Status).and_return(true)
      allow(HomeTimelineDatabase).to receive(:status_creation_reader_available?).with(Account).and_return(true)
    end

    include_examples 'committed quote creation', 0, 1
    include_examples 'quote target disappearing after the requested boost lookup', true
    include_examples 'quote association read boundaries', true
    include_examples 'quote acceptance counter snapshot', true
    include_examples 'quote policy pair reads', true

    it 'keeps the loaded status stat snapshot for the counter', :aggregate_failures do
      stat = StatusStat.create!(status: quoted_status, quotes_count: 2)
      captured = []
      expect(NativeStatusCreationQueries::ParentStatusStat).not_to receive(:call)
      observe_target_quote_checks do |target, _|
        captured << target.status_stat
        stat.update_columns(quotes_count: 5) if captured.one?
      end

      post_quote

      expect(response).to have_http_status(:ok)
      expect(captured.size).to eq(2)
      expect(captured.last).to equal(captured.first)
      expect(stat.reload.quotes_count).to eq(3)
    end

    it 'does not replay acceptance after the real typed stat read fails to return to the counter callback', :aggregate_failures do
      stat = StatusStat.create!(status: quoted_status, quotes_count: 2)
      expect(Quote).to receive(:create).once.and_wrap_original do |create, **attributes|
        create.call(**attributes).tap { |quote| expect(quote).to receive(:accept!).once.and_call_original }
      end
      expect(NativeStatusCreationQueries::ParentStatusStat).to receive(:call).with(anything, status_id: quoted_status.id).once.and_wrap_original do |read, db, **binds|
        expect(db.pg.transaction_status).to eq(PG::PQTRANS_IDLE)
        read.call(db, **binds)
        raise IOError, 'stat read response lost'
      end

      expect { post_quote }.to raise_error(IOError, 'stat read response lost')

      status = user.account.statuses.sole
      expect(status.quote).to be_accepted
      expect(status.mentions.sole).to be_silent
      expect(stat.reload.quotes_count).to eq(2)
      expect(ActivityPub::DistributionWorker).not_to have_enqueued_sidekiq_job(status.id)
    end

    it 'keeps the stock author association when its direct reader is unavailable', :aggregate_failures do
      allow(HomeTimelineDatabase).to receive(:status_creation_reader_available?).with(Account).and_return(false)

      post_quote

      expect(response).to have_http_status(:ok)
      expect(user.account.statuses.sole.quote).to be_accepted
      expect(NativeStatusCreationQueries::RequestedQuoteStatus).to have_received(:call).with(anything, id: quoted_status.id).once
      expect(NativeStatusCreationQueries::QuoteTargetAccount).not_to have_received(:call)
    end

    it 'reads only the requested boost and authorizes the proper original', :aggregate_failures do
      boost = Fabricate(:status, reblog: quoted_status)
      Block.create!(account_id: boost.account_id, target_account_id: user.account_id)

      post_quote(boost.id)

      expect(response).to have_http_status(:ok)
      expect(user.account.statuses.sole.quote).to have_attributes(state: 'accepted', quoted_status_id: quoted_status.id)
      expect(NativeStatusCreationQueries::RequestedQuoteStatus).to have_received(:call).with(anything, id: boost.id).once
      expect(NativeStatusCreationQueries::RequestedQuoteStatus).not_to have_received(:call).with(anything, id: quoted_status.id)
      expect(NativeStatusCreationQueries::QuoteTargetAccount).not_to have_received(:call)
    end

    it 'leaves the author association on stock for a rich quote request', :aggregate_failures do
      post_quote(status: 'Quote with a #tag')

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body[:tags]).to contain_exactly(a_hash_including(name: 'tag'))
      expect(NativeStatusCreationQueries::RequestedQuoteStatus).to have_received(:call).with(anything, id: quoted_status.id).once
      expect(NativeStatusCreationQueries::QuoteTargetAccount).not_to have_received(:call)
    end

    it 'does not retry a discarded requested boost via the stock lookup', :aggregate_failures do
      boost = Fabricate(:status, reblog: quoted_status)
      boost.update_column(:deleted_at, Time.current)
      allow(Status).to receive(:find).and_call_original

      post_quote(boost.id)

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body[:error]).to eq(I18n.t('statuses.errors.quoted_status_not_found'))
      expect(user.account.statuses).to be_empty
      expect(NativeStatusCreationQueries::RequestedQuoteStatus).to have_received(:call).with(anything, id: boost.id).once
      expect(Status).not_to have_received(:find).with(boost.id.to_s)
    end

    it 'keeps the stock ID cast for a noncanonical ID', :aggregate_failures do
      post_quote("0#{quoted_status.id}")

      expect(response).to have_http_status(:ok)
      expect(user.account.statuses.sole.quote.quoted_status_id).to eq(quoted_status.id)
      expect(NativeStatusCreationQueries::RequestedQuoteStatus).not_to have_received(:call)
    end

    it 'keeps the stock target lookup without the request opt-in', :aggregate_failures do
      post_quote(request_headers: headers)

      expect(response).to have_http_status(:ok)
      expect(user.account.statuses.sole.quote).to be_accepted
      expect(NativeStatusCreationQueries::RequestedQuoteStatus).not_to have_received(:call)
    end

    it 'keeps the stock target lookup when a direct reader is unavailable', :aggregate_failures do
      allow(HomeTimelineDatabase).to receive(:status_creation_reader_available?).with(Status).and_return(false)

      post_quote

      expect(response).to have_http_status(:ok)
      expect(user.account.statuses.sole.quote).to be_accepted
      expect(NativeStatusCreationQueries::RequestedQuoteStatus).not_to have_received(:call)
    end

    it 'falls back before authorization on a recoverable read error', :aggregate_failures do
      allow(NativeStatusCreationQueries::RequestedQuoteStatus).to receive(:call).and_raise(PG::InvalidSqlStatementName)
      checks = []
      observe_target_quote_checks { |_, allowed| checks << allowed }

      post_quote

      expect(response).to have_http_status(:ok)
      expect(user.account.statuses.sole.quote).to be_accepted
      expect(checks).to eq([true, true])
      expect(NativeStatusCreationQueries::RequestedQuoteStatus).to have_received(:call).with(anything, id: quoted_status.id).once
      expect(NativeStatusCreationQueries::InsertPlainStatus).not_to have_received(:call)
    end
  end
end
