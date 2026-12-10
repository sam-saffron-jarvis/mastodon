# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native graph follow write', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:follows'

  let!(:user) { Fabricate(:user) }
  let!(:target) { Fabricate(:account) }
  let(:actor) { user.account }

  around do |example|
    ClimateControl.modify(QSQL_WRITE_EXPERIMENT: '1') { example.run }
  end

  before do
    allow(LocalNotificationWorker).to receive(:perform_async)
    allow(MergeWorker).to receive_messages(perform_async: nil, push_bulk: nil)
    allow(ActivityPub::DeliveryWorker).to receive(:perform_async)
  end

  it 'commits the first open-local follow before notification and the home and list merges', :aggregate_failures do
    list = Lists::List.create!(actor, title: 'Followed accounts')
    Lists::List.create!(actor, title: 'Empty list')
    allow(NativeGraphWriteQueries::InsertFollow).to receive(:call).and_wrap_original do |original, db, **binds|
      expect(Follow.current_transaction).to be_open
      expect(HomeFeed.new(actor)).to be_regenerating
      expect(follows_remaining).to eq('400')
      original.call(db, **binds)
    end

    allow(Rails.cache).to receive(:delete).and_call_original
    expect(Rails.cache).to receive(:delete).with(['relationships', actor.id, target.id]).once.ordered.and_wrap_original do |original, key|
      expect(Follow.current_transaction).to_not be_open
      original.call(key)
    end
    expect(Rails.cache).to receive(:delete).with(['relationships', target.id, actor.id]).once.ordered.and_call_original
    expect(Rails.cache).to receive(:delete).with("follow_recommendations/#{actor.id}").once.ordered.and_call_original
    expect(LocalNotificationWorker).to receive(:perform_async).with(target.id, kind_of(Integer), 'Follow', 'follow').once.ordered.and_wrap_original do |original, *args|
      expect(Follow.current_transaction).to_not be_open
      expect(Follow.find(args[1])).to have_attributes(account_id: actor.id, target_account_id: target.id)
      expect(actor.reload.following_count).to eq(1)
      expect(target.reload.followers_count).to eq(1)
      expect(follows_remaining).to eq('399')
      # Model a list addition as soon as the committed edge is visible.
      Lists::Membership.create!(list:, account: target)
      original.call(*args)
    end
    expect(MergeWorker).to receive(:perform_async).with(target.id, actor.id, 'home').once.ordered.and_call_original
    expect(MergeWorker).to receive(:push_bulk).with([list.id]).once.ordered.and_call_original

    now = Time.now.utc.change(usec: 999_999) + Rational(9, 10_000_000)
    travel_to(now, with_usec: true) do
      expect(request_follow(params: { reblogs: false, notify: true, languages: %w(en es), ref: 'profile' })).to include(endpoint: :account_follow, path: :native)
      expect(redis.get("activity:interactions:#{now.beginning_of_day.to_i}").to_i).to eq(1)
      expect(redis.hget("activity:feature_usage:follow:#{now.beginning_of_day.to_i}", 'profile').to_i).to eq(1)
    end
    expect(@follow_inserts.sole.payload[:rows]).to eq(1)
    expect(@follow_updates).to be_empty
    expect(response).to have_http_status(200)
    expect(response.parsed_body).to include(following: true, requested: false, showing_reblogs: false, notifying: true, languages: %w(en es))
    relation = actor.active_relationships.sole
    expect(relation).to have_attributes(created_at: now.floor(6), updated_at: now.floor(6), show_reblogs: false, notify: true, languages: %w(en es))
    # The stock URI join treats 'payloads' as a path segment to replace, not a directory.
    uuid_path = %r{\A/[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}\z}
    expect(URI.parse(relation.uri)).to have_attributes(host: Rails.configuration.x.local_domain, path: uuid_path)
    expect(HomeFeed.new(actor)).to be_regenerating
    expect(LocalNotificationWorker.jobs.pluck('args')).to eq([[target.id, relation.id, 'Follow', 'follow']])
    expect(MergeWorker.jobs.pluck('args')).to eq([[target.id, actor.id, 'home'], [target.id, list.id, 'list']])
    expect(ActivityPub::DeliveryWorker).to_not have_received(:perform_async)
  end

  context 'with the separate follow read opt-in' do
    around do |example|
      ClimateControl.modify(QSQL_FOLLOW_READ_EXPERIMENT: '1') { example.run }
    end

    before do
      user.update!(current_sign_in_at: Time.current)
      token.update!(last_used_at: Time.current)
    end

    it 'reads auth independently, checks the live edge, and renders after the fresh insert', :aggregate_failures do
      target.follow!(actor)
      Fabricate(:account_note, account: actor, target_account: target, comment: 'Keep this note')

      labels = follow_read_labels do
        expect(request_follow(params: { notify: true })).to include(path: :native)
      end
      expect(labels).to eq(%w(NativeApiAuthQueries::Discriminator NativeApiAuthQueries::Lookup HomeStatusPageQueries::Follows NativeGraphWriteQueries::InsertFollow NativePolledReadQueries::Relationships))
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(following: true, followed_by: true, notifying: true, requested: false, note: 'Keep this note')
      candidate = response.body

      Rails.cache.delete(['relationships', actor.id, target.id])
      expect(follow_read_labels { request_follow(opt_in: false) }).to be_empty
      expect(response.body).to eq(candidate)
      expect(LocalNotificationWorker).to have_received(:perform_async).once
      expect(MergeWorker).to have_received(:perform_async).once
    end

    it 'keeps an outer transaction on the existing stock dispatch', :aggregate_failures do
      Follow.transaction do
        labels = follow_read_labels do
          expect(request_follow).to include(path: :stock, reason: :outer_transaction)
        end
        expect(labels).to be_empty
        raise ActiveRecord::Rollback
      end
      expect(actor.active_relationships).to be_empty
    end

    it 'rejects a token revoked after throttle classification without touching the follow', :aggregate_failures do
      allow(NativeApiAuth).to receive(:discriminator).and_wrap_original do |lookup, credential|
        lookup.call(credential).tap { token.update_column(:revoked_at, Time.current) }
      end

      expect(follow_read_labels { expect(request_follow).to be_nil }).to eq(%w(NativeApiAuthQueries::Discriminator NativeApiAuthQueries::Lookup))
      expect(response).to have_http_status(:unauthorized)
      expect_no_committed_follow
    end

    it 'does not replay the committed service if the typed response read fails', :aggregate_failures do
      allow(NativePolledReadQueries::Relationships).to receive(:call).and_raise('relationship response failure')

      expect { request_follow }.to raise_error(RuntimeError, 'relationship response failure')
      expect(actor.active_relationships.where(target_account: target).count).to eq(1)
      expect(actor.reload.following_count).to eq(1)
      expect(follows_remaining).to eq('399')
      expect(LocalNotificationWorker).to have_received(:perform_async).once
      expect(MergeWorker).to have_received(:perform_async).once
    end

    def follow_read_labels(&block)
      capture_notifications('sql.qsql', &block).map { |event| event.payload[:label] }.grep(/\A(?:NativeApiAuthQueries::|HomeStatusPageQueries::Follows\z|NativeGraphWriteQueries::InsertFollow\z|NativePolledReadQueries::Relationships\z)/)
    end
  end

  it 'inserts default options without marking an already-populated home feed partial', :aggregate_failures do
    actor.follow!(Fabricate(:account))

    expect(request_follow).to include(path: :native)
    expect(@follow_inserts.sole.payload[:rows]).to eq(1)
    expect(actor.active_relationships.find_by!(target_account: target)).to have_attributes(show_reblogs: true, notify: false, languages: nil)
    expect(actor.reload.following_count).to eq(2)
    expect(follows_remaining).to eq('399')
    expect(HomeFeed.new(actor)).to_not be_regenerating
  end

  it 'leaves fresh writes stock without either opt-in and inside an outer transaction', :aggregate_failures do
    token # Keep the lazily created bearer token outside the rollback below.

    Follow.transaction do
      expect(request_follow).to include(path: :stock, reason: :outer_transaction)
      expect(response).to have_http_status(200)
      expect(@follow_inserts).to be_empty
      expect(actor.active_relationships.exists?(target_account: target)).to be(true)
      raise ActiveRecord::Rollback
    end
    expect(actor.active_relationships).to be_empty
    expect(follows_remaining).to eq('400')

    expect(request_follow(opt_in: false)).to be_nil
    expect(response).to have_http_status(200)
    expect(@follow_inserts).to be_empty
    expect(actor.active_relationships.exists?(target_account: target)).to be(true)

    other = Fabricate(:account)
    ClimateControl.modify(QSQL_WRITE_EXPERIMENT: nil) do
      expect(request_follow(account: other)).to be_nil
      expect(response).to have_http_status(200)
      expect(@follow_inserts).to be_empty
      expect(actor.active_relationships.exists?(target_account: other)).to be(true)
    end
  end

  it 'returns the stock validation error before inserting or charging quota', :aggregate_failures do
    actor.account_stat.update!(following_count: FollowLimitValidator::LIMIT)
    params = { languages: %w(invalid-language) }
    request_follow(params:, opt_in: false)
    expect(response).to have_http_status(422)
    stock_body = response.parsed_body

    expect(request_follow(params:)).to be_nil
    expect(response).to have_http_status(422)
    expect(response.parsed_body).to eq(stock_body)
    expect(stock_body[:error]).to include(I18n.t('users.follow_limit_reached', limit: FollowLimitValidator::LIMIT), 'Languages is invalid')
    expect(@follow_inserts).to be_empty
    expect(actor.reload.following_count).to eq(FollowLimitValidator::LIMIT)
    expect(follows_remaining).to eq('400')
    expect(HomeFeed.new(actor)).to be_regenerating
    expect_no_committed_follow
  end

  it 'rolls back a fresh insert at the same quota boundary as stock', :aggregate_failures do
    freeze_time do
      redis.set("rate_limit:#{actor.id}:follows:#{Time.now.to_i / 1.day.to_i}", 400)
      request_follow(opt_in: false)
      expect(response).to have_http_status(429)
      stock_body = response.parsed_body
      stock_headers = response.headers.slice('X-RateLimit-Limit', 'X-RateLimit-Remaining', 'X-RateLimit-Reset')

      expect(request_follow).to be_nil
      expect(response).to have_http_status(429)
      expect(response.parsed_body).to eq(stock_body)
      expect(response.headers.slice(*stock_headers.keys)).to eq(stock_headers)
      expect(response.headers['X-RateLimit-Remaining']).to eq('0')
      expect(@follow_inserts.sole.payload[:rows]).to eq(1)
      expect(follows_remaining).to eq('0')
    end
    expect(actor.reload.following_count).to eq(0)
    expect(HomeFeed.new(actor)).to be_regenerating
    expect_no_committed_follow
  end

  it 'rolls back both counters and compensates the quota if the save fails after the counter writes', :aggregate_failures do
    allow(AccountStat).to receive(:upsert).and_wrap_original do |original, attributes, **options|
      result = original.call(attributes, **options)
      if attributes[:account_id] == target.id && attributes.key?(:followers_count)
        expect(follows_remaining).to eq('399')
        raise 'follow counter failure'
      end
      result
    end
    allow(Rails.cache).to receive(:delete).and_call_original
    expect(Rails.cache).to receive(:delete).with(['relationships', actor.id, target.id]).never
    expect(Rails.cache).to receive(:delete).with(['relationships', target.id, actor.id]).never
    expect(Rails.cache).to receive(:delete).with("follow_recommendations/#{actor.id}").never

    writes = capture_notifications('sql.qsql') do
      expect { request_follow }.to raise_error(RuntimeError, 'follow counter failure')
    end
    expect(writes.map { |event| event.payload[:label] }).to include('NativeGraphWriteQueries::InsertFollow')
    expect(follows_remaining).to eq('400')
    expect(actor.reload.following_count).to eq(0)
    expect(HomeFeed.new(actor)).to be_regenerating
    expect_no_committed_follow
  end

  it 'uses the stock finder and applies options after a concurrent insert wins', :aggregate_failures do
    winner_id = nil
    competing_actor = Account.find(actor.id)
    competing_target = Account.find(target.id)
    request_thread = Thread.current
    allow(NativeGraphWriteQueries::InsertFollow).to receive(:call).and_wrap_original do |original, db, **binds|
      raise 'The stock race winner reached the native insert' unless Thread.current.equal?(request_thread)

      # Validation has run. Commit the other writer (no native insert hook) on
      # its own connection before attempting the insert that loses the race.
      winner_id = on_separate_database_connection(Follow) do
        competing_actor.follow!(competing_target, rate_limit: true).id
      end
      original.call(db, **binds)
    end

    expect(request_follow(params: { reblogs: false })).to include(path: :stock)
    expect(@follow_inserts.sole.payload[:error]).to have_attributes(class_name: 'ActiveRecord::RecordNotUnique', sqlstate: '23505')
    expect(@follow_updates).to be_empty
    expect(response).to have_http_status(200)
    expect(response.parsed_body).to include(following: true, requested: false, showing_reblogs: false)
    expect(actor.active_relationships.sole).to have_attributes(id: winner_id, show_reblogs: false)
    expect(actor.reload.following_count).to eq(1)
    expect(target.reload.followers_count).to eq(1)
    expect(follows_remaining).to eq('399')
    expect(LocalNotificationWorker).to have_received(:perform_async).with(target.id, winner_id, 'Follow', 'follow').once
    expect(MergeWorker).to have_received(:perform_async).with(target.id, actor.id, 'home').once
  end

  it 'does not offer a replacement edge from the existing-follow branch to the new writer', :aggregate_failures do
    old_follow = actor.follow!(target)
    allow(FollowService).to receive(:new).and_wrap_original do |original|
      original.call.tap do |service|
        allow(service).to receive(:change_follow_options!).and_wrap_original do |change, &writer|
          old_follow.destroy!
          change.call(&writer)
        end
      end
    end

    expect(request_follow(params: { notify: true })).to include(path: :stock)
    expect(@follow_inserts).to be_empty
    expect(@follow_updates).to be_empty
    expect(actor.active_relationships.sole).to have_attributes(id: not_eq(old_follow.id), notify: true)
    expect(follows_remaining).to eq('400')
    expect(HomeFeed.new(actor)).to_not be_regenerating
    expect(LocalNotificationWorker).to_not have_received(:perform_async)
    expect(MergeWorker).to_not have_received(:perform_async)
  end

  it 'does not retry a fresh insert after a simulated lost commit acknowledgement', :aggregate_failures do
    insert_returned = false
    allow(NativeGraphWriteQueries::InsertFollow).to receive(:call).and_wrap_original do |original, db, **binds|
      original.call(db, **binds).tap { insert_returned = true }
    end
    allow(Follow.lease_connection).to receive(:commit_db_transaction).and_wrap_original do |commit|
      commit.call
      if insert_returned
        insert_returned = false
        raise ActiveRecord::ConnectionFailed, 'lost follow COMMIT acknowledgement'
      end
    end

    events = capture_notifications(/\A(?:sql\.qsql|sql\.active_record|native\.write_spike)\z/) do
      expect { request_follow }.to raise_error(ActiveRecord::ConnectionFailed, 'lost follow COMMIT acknowledgement')
    end
    expect(events.map { |event| event.payload[:label] }.count('NativeGraphWriteQueries::InsertFollow')).to eq(1)
    expect(events.map(&:name)).to_not include('native.write_spike')
    expect(events.map { |event| event.payload[:sql] }).to_not include(a_string_matching(/\bINSERT INTO "follows"/))
    expect(actor.active_relationships.sole).to have_attributes(target_account_id: target.id)
    expect(LocalNotificationWorker).to_not have_received(:perform_async)
    expect(MergeWorker).to_not have_received(:perform_async)
    expect(MergeWorker).to_not have_received(:push_bulk)
  end

  it 'does not retry or enqueue subsequent work when notification scheduling fails after commit', :aggregate_failures do
    expect(FollowService).to receive(:new).once.and_call_original
    expect(LocalNotificationWorker).to receive(:perform_async).once.and_raise('notification scheduling failed')

    writes = capture_notifications('sql.qsql') do
      expect { request_follow }.to raise_error(RuntimeError, 'notification scheduling failed')
    end
    expect(writes.map { |event| event.payload[:label] }.count('NativeGraphWriteQueries::InsertFollow')).to eq(1)
    expect(actor.active_relationships.sole).to have_attributes(target_account_id: target.id)
    expect(actor.reload.following_count).to eq(1)
    expect(target.reload.followers_count).to eq(1)
    expect(follows_remaining).to eq('399')
    expect(HomeFeed.new(actor)).to be_regenerating
    expect(MergeWorker).to_not have_received(:perform_async)
    expect(MergeWorker).to_not have_received(:push_bulk)
  end

  it 'updates existing options without repeating first-follow effects', :aggregate_failures do
    relation = actor.follow!(target, reblogs: false, rate_limit: true).reload

    expect(request_follow(params: { notify: true, languages: %w(en es) })).to include(path: :native)
    expect(@follow_inserts).to be_empty
    sql = @follow_updates.sole.payload[:sql]
    expect(sql).to match(/\bSET updated_at.*notify.*languages.*WHERE id\b/)
    expect(sql).to_not include('show_reblogs')
    expect(response.parsed_body).to include(following: true, notifying: true, languages: %w(en es), showing_reblogs: false)
    expect(follows_remaining).to eq('399')
    expect(actor.active_relationships.sole).to have_attributes(id: relation.id, uri: relation.uri, created_at: relation.created_at, languages: %w(en es), notify: true, show_reblogs: false)
    expect(actor.reload.following_count).to eq(1)
    expect(target.reload.followers_count).to eq(1)
    expect(HomeFeed.new(actor).regenerating?).to be(false)
    expect(LocalNotificationWorker).to_not have_received(:perform_async)
    expect(MergeWorker).to_not have_received(:perform_async)
    expect(MergeWorker).to_not have_received(:push_bulk)
    expect(ActivityPub::DeliveryWorker).to_not have_received(:perform_async)
  end

  it 'invalidates caches in stock order after commit, but leaves a repeated edit untouched', :aggregate_failures do
    follow = actor.follow!(target, languages: %w(en))
    forward_key = ['relationships', actor.id, target.id]
    reverse_key = ['relationships', target.id, actor.id]
    recommendations_key = "follow_recommendations/#{actor.id}"
    allow(Rails.cache).to receive(:delete).and_call_original
    expect(Rails.cache).to receive(:delete).with(forward_key).once.ordered.and_wrap_original do |original, key|
      expect(Follow.current_transaction).to_not be_open
      expect(follow.reload.languages).to eq([])
      original.call(key)
    end
    expect(Rails.cache).to receive(:delete).with(reverse_key).once.ordered.and_call_original
    expect(Rails.cache).to receive(:delete).with(recommendations_key).once.ordered.and_call_original

    expect(request_follow(params: { reblogs: false, languages: [] })).to include(path: :native)
    expect(response.parsed_body).to include(showing_reblogs: false)
    expect(follow.reload).to have_attributes(show_reblogs: false, languages: [])
    updated_at = follow.updated_at

    expect(request_follow(params: { reblogs: false, languages: [] })).to include(path: :stock)
    expect(@follow_updates).to be_empty
    expect(follow.reload.updated_at).to eq(updated_at)
  end

  it 'requires both opt-ins for an existing option change', :aggregate_failures do
    follow = actor.follow!(target)
    expect(request_follow(params: { notify: true }, opt_in: false)).to be_nil
    expect(@follow_updates).to be_empty
    expect(follow.reload.notify).to be(true)

    ClimateControl.modify(QSQL_WRITE_EXPERIMENT: nil) do
      expect(request_follow(params: { notify: false })).to be_nil
      expect(@follow_updates).to be_empty
      expect(follow.reload.notify).to be(false)
    end
  end

  it 'preserves model validation errors without issuing the option UPDATE', :aggregate_failures do
    follow = actor.follow!(target)
    params = { notify: true, languages: %w(invalid-language) }
    request_follow(params:, opt_in: false)
    expect(response).to have_http_status(422)
    stock_body = response.parsed_body

    request_follow(params:)
    expect(response).to have_http_status(422)
    expect(response.parsed_body).to eq(stock_body)
    expect(@follow_updates).to be_empty
    expect(follow.reload.notify).to be(false)
  end

  it 'uses the stock edit when an outer transaction is open', :aggregate_failures do
    follow = actor.follow!(target)
    Follow.transaction do
      expect(request_follow(params: { notify: true })).to include(path: :stock, reason: :outer_transaction)
      expect(@follow_updates).to be_empty
      expect(follow.reload.notify).to be(true)
      raise ActiveRecord::Rollback
    end
    expect(follow.reload.notify).to be(false)
  end

  it 'does not recreate a follow if the option UPDATE affects no rows', :aggregate_failures do
    follow = actor.follow!(target)
    allow(Qsql.source).to receive(:transaction).and_wrap_original do |original, **options, &block|
      original.call(**options) do |*args|
        Follow.where(id: follow.id).delete_all if options[:connection_owner] == Follow
        block.call(*args)
      end
    end

    expect(request_follow(params: { notify: true })).to include(path: :native)
    expect(@follow_updates.sole.payload[:rows]).to eq(0)
    # The fixture's association target can still hold the deleted Follow.
    expect(Follow.where(account_id: actor.id, target_account_id: target.id)).to be_empty
    expect(LocalNotificationWorker).to_not have_received(:perform_async)
    expect(MergeWorker).to_not have_received(:perform_async)
  end

  it 'does not retry after a simulated lost commit acknowledgement', :aggregate_failures do
    follow = actor.follow!(target)
    expect(FollowService).to receive(:new).once.and_call_original
    allow(Qsql.source).to receive(:transaction).and_wrap_original do |original, **options, &block|
      result = original.call(**options, &block)
      raise PG::ConnectionBad, 'lost COMMIT acknowledgement' if options[:connection_owner] == Follow

      result
    end

    writes = capture_notifications('sql.active_record') do
      expect { request_follow(params: { notify: true }) }.to raise_error(PG::ConnectionBad, 'lost COMMIT acknowledgement')
    end
    expect(writes.map { |event| event.payload[:sql] }).to_not include(a_string_matching(/\bUPDATE "follows"/))
    expect(follow.reload.notify).to be(true)
    expect(LocalNotificationWorker).to_not have_received(:perform_async)
    expect(MergeWorker).to_not have_received(:perform_async)
  end

  context 'with a locked local target' do
    let!(:target) { Fabricate(:account, locked: true) }

    it 'creates and edits a follow request without merging feeds or incrementing counters', :aggregate_failures do
      expect(request_follow).to include(path: :stock)
      expect(@follow_inserts).to be_empty
      expect(response.parsed_body).to include(following: false, requested: true)
      follow_request = FollowRequests.find_pair!(actor, target)

      expect(request_follow(params: { reblogs: false })).to include(path: :stock)
      expect(response.parsed_body).to include(following: false, requested: true, showing_reblogs: false)
      expect(FollowRequests.find_pair!(actor, target).id).to eq(follow_request.id)
      expect(actor.reload.following_count).to eq(0)
      expect(LocalNotificationWorker).to have_received(:perform_async).with(target.id, follow_request.id, 'FollowRequest', 'follow_request').once
      expect(MergeWorker).to_not have_received(:perform_async)
    end

    it 'keeps option updates on an existing locked follow stock' do
      follow = actor.follow!(target)

      expect(request_follow(params: { notify: true })).to include(path: :stock)
      expect(@follow_updates).to be_empty
      expect(follow.reload.notify).to be(true)
    end
  end

  context 'with a pending request after the target unlocks' do
    it 'edits the pending request and does not create the confirmed edge', :aggregate_failures do
      pending = actor.request_follow!(target)

      expect(request_follow(params: { notify: true })).to include(path: :stock)
      expect(@follow_inserts).to be_empty
      expect(@follow_updates).to be_empty
      expect(FollowRequests.find_pair!(actor, target)).to have_attributes(id: pending.id, notify: true)
      expect(follows_remaining).to eq('400')
      expect(HomeFeed.new(actor)).to_not be_regenerating
      expect_no_committed_follow
    end
  end

  context 'with a silenced actor' do
    before { actor.silence! }

    it 'keeps the follow request stock even for an open local target', :aggregate_failures do
      expect(request_follow).to include(path: :stock)
      expect(response).to have_http_status(200)
      expect(@follow_inserts).to be_empty
      expect(response.parsed_body).to include(following: false, requested: true)
      expect(actor.active_relationships).to be_empty
      expect(actor).to be_requested(target)
      expect(MergeWorker).to_not have_received(:perform_async)
      expect(MergeWorker).to_not have_received(:push_bulk)
    end
  end

  context 'with a remote ActivityPub target' do
    let!(:target) { Fabricate(:remote_account, protocol: :activitypub) }

    it 'keeps the pending request and only prepares the stock ActivityPub delivery', :aggregate_failures do
      expect(request_follow).to include(path: :stock)
      expect(@follow_inserts).to be_empty
      expect(response.parsed_body).to include(following: true, requested: false) # Stock response for an open remote target.
      expect(FollowRequests.find_pair!(actor, target).target_account_id).to eq(target.id)
      expect(ActivityPub::DeliveryWorker).to have_received(:perform_async).with(match_json_values(type: 'Follow'), actor.id, target.inbox_url, { 'bypass_availability' => true }).once
      expect(LocalNotificationWorker).to_not have_received(:perform_async)
    end

    it 'leaves domain blocking rejection unchanged', :aggregate_failures do
      actor.block_domain!(target.domain)
      expect_stock_rejection
    end
  end

  it 'checks the block policy before offering an existing edit to the writer', :aggregate_failures do
    follow = actor.follow!(target)
    target.block!(actor)

    expect(request_follow(params: { notify: true })).to be_nil
    expect(@follow_updates).to be_empty
    expect(response).to have_http_status(403)
    expect(follow.reload.notify).to be(false)
  end

  it 'leaves outgoing account blocking rejection unchanged' do
    actor.block!(target)
    expect_stock_rejection
  end

  it 'leaves incoming account blocking rejection unchanged' do
    target.block!(actor)
    expect_stock_rejection
  end

  it 'keeps self-follow rejection ahead of dispatch', :aggregate_failures do
    expect(request_follow(account: actor)).to be_nil
    expect(response).to have_http_status(403)
    expect(actor.active_relationships).to be_empty
  end

  def follows_remaining
    RateLimiter.new(actor, family: :follows).to_headers.fetch('X-RateLimit-Remaining')
  end

  def expect_stock_rejection
    expect(request_follow(opt_in: false)).to be_nil
    expect(response).to have_http_status(403)
    stock_body = response.parsed_body
    expect(request_follow(params: { notify: true })).to be_nil
    expect(@follow_updates).to be_empty
    expect(response).to have_http_status(403)
    expect(response.parsed_body).to eq(stock_body)
    expect(actor.active_relationships).to be_empty
    expect(actor).to_not be_requested(target)
    expect(LocalNotificationWorker).to_not have_received(:perform_async)
    expect(ActivityPub::DeliveryWorker).to_not have_received(:perform_async)
  end

  def expect_no_committed_follow
    expect(actor.active_relationships).to be_empty
    expect(target.reload.followers_count).to eq(0)
    expect(LocalNotificationWorker).to_not have_received(:perform_async)
    expect(MergeWorker).to_not have_received(:perform_async)
    expect(MergeWorker).to_not have_received(:push_bulk)
    expect(ActivityPub::DeliveryWorker).to_not have_received(:perform_async)
  end

  def request_follow(account: target, params: {}, opt_in: true)
    request_headers = opt_in ? headers.merge('X-Qsql-Write' => '1') : headers
    events = capture_notifications('native.write_spike') do
      writes = capture_notifications('sql.qsql') do
        post "/api/v1/accounts/#{account.id}/follow", headers: request_headers, params:, as: :json
      end
      @follow_inserts = writes.select { |event| event.payload[:label] == 'NativeGraphWriteQueries::InsertFollow' }
      @follow_updates = writes.select { |event| event.payload[:label].start_with?('NativeGraphWriteQueries::UpdateFollowOptions') }
    end
    events.sole.payload unless events.empty?
  end
end
