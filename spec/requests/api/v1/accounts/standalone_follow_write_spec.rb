# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Account follow transaction boundaries', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:follows'

  let(:target) { Fabricate(:account) }
  let(:actor) { user.account }

  it 'does not read a target or write a follow for an unauthenticated request', :aggregate_failures do
    expect(FollowService).not_to receive(:new)

    request_follow(authorization: {})

    expect(response).to have_http_status(:unauthorized)
    expect_no_follow
  end

  it 'rejects a bearer with no owner before the follow service', :aggregate_failures do
    token.update!(resource_owner_id: nil)
    expect(FollowService).not_to receive(:new)

    request_follow

    expect(response).to have_http_status(:unprocessable_content)
    expect_no_follow
  end

  it 'tracks an overdue bearer even though its scope is denied', :aggregate_failures do
    token.update!(scopes: 'read:accounts', last_used_at: 25.hours.ago)
    expect(FollowService).not_to receive(:new)

    freeze_time do
      request_follow

      expect(response).to have_http_status(:forbidden)
      expect(token.reload.last_used_at).to eq(Time.current)
    end
    expect_no_follow
  end

  it 'does not reuse a failed bearer lookup in the next request', :aggregate_failures do
    credential = "old-credential-#{token.id}"
    authorization = { 'Authorization' => "Bearer #{credential}" }

    request_follow(authorization:)
    expect(response).to have_http_status(:unauthorized)
    expect_no_follow

    token.update!(token: credential)
    request_follow(authorization:)

    expect(response).to have_http_status(:ok)
    expect(follow).to be_present
  end

  it 'rejects a revoked bearer', :aggregate_failures do
    token.update!(revoked_at: Time.current)
    expect(FollowService).not_to receive(:new)

    request_follow

    expect(response).to have_http_status(:unauthorized)
    expect_no_follow
  end

  it 'does not follow a target that has requested deletion', :aggregate_failures do
    AccountLifecycle::Availability.request_deletion!(target)
    expect(FollowService).not_to receive(:new)

    request_follow

    expect(response).to have_http_status(:not_found)
    expect_no_follow
  end

  it 'does not follow a local target whose user is pending approval', :aggregate_failures do
    target.user.update_column(:approved, false)
    expect(FollowService).not_to receive(:new)

    request_follow

    expect(response).to have_http_status(:not_found)
    expect_no_follow
  end

  it 'does not follow an unconfirmed local user', :aggregate_failures do
    target.user.update_column(:confirmed_at, nil)
    expect(FollowService).not_to receive(:new)

    request_follow

    expect(response).to have_http_status(:not_found)
    expect_no_follow
  end

  it 'rolls back the insert on quota rejection before applying either counter', :aggregate_failures do
    expect(Relationships::Follows::Queries::Insert).to receive(:call).once.and_call_original
    expect(AccountStatQueries::UpsertFollowingCount).not_to receive(:call)
    expect(AccountStatQueries::UpsertFollowersCount).not_to receive(:call)

    freeze_time do
      redis.set("rate_limit:#{actor.id}:follows:#{Time.now.to_i / 1.day.to_i}", 400)
      request_follow

      expect(response).to have_http_status(:too_many_requests)
      expect(response.headers.fetch('X-RateLimit-Remaining')).to eq('0')
      expect(remaining).to eq('0')
    end

    expect_no_follow
    expect(HomeFeed.new(actor)).to be_regenerating
  end

  it 'creates missing counter rows with the expected defaults', :aggregate_failures do
    actor.account_stat.destroy
    target.account_stat.destroy

    request_follow

    expect(response).to have_http_status(:ok)
    expect(actor.reload.account_stat).to have_attributes(following_count: 1, followers_count: 0, statuses_count: 0)
    expect(target.reload.account_stat).to have_attributes(following_count: 0, followers_count: 1, statuses_count: 0)
    expect(remaining).to eq('399')
  end

  it 'reads the live account stat before validating a new edge', :aggregate_failures do
    expect(Relationships::Follows::Queries::Insert).not_to receive(:call)
    allow(HomeFeed).to receive(:new).and_wrap_original do |new_feed, *args|
      new_feed.call(*args).tap do
        on_separate_database_connection(ApplicationRecord) do
          Account.find(actor.id).account_stat.update!(following_count: FollowLimitValidator::LIMIT)
        end
      end
    end

    request_follow

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body[:error]).to include(I18n.t('users.follow_limit_reached', limit: FollowLimitValidator::LIMIT))
    expect(follow).to be_nil
    expect(target.reload.followers_count).to eq(0)
    expect(remaining).to eq('400')
    expect_no_follow_jobs
  end

  it 'rolls back the edge and both counters and refunds quota after a late statement error', :aggregate_failures do
    allow(AccountStatQueries::UpsertFollowersCount).to receive(:call).and_wrap_original do |increment, db, **binds|
      increment.call(db, **binds)
      db.pg.exec('SELECT 1 / 0').clear
    end
    expect_cache_unchanged

    expect { request_follow }.to raise_error(PG::DivisionByZero, /division by zero/)

    expect_no_follow
    expect(remaining).to eq('400')
  end

  it 'rolls back both counters and refunds quota when PostgreSQL explicitly rejects COMMIT', :aggregate_failures do
    allow(AccountStatQueries::UpsertFollowersCount).to receive(:call).and_wrap_original do |increment, db, **binds|
      increment.call(db, **binds).tap do
        db.pg.exec('CREATE TEMP TABLE follow_commit_check (n integer UNIQUE DEFERRABLE INITIALLY DEFERRED) ON COMMIT DROP').clear
        db.pg.exec('INSERT INTO follow_commit_check (n) VALUES (1), (1)').clear
      end
    end
    expect_cache_unchanged

    request_follow

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body).to include(error: 'Duplicate record')

    expect_no_follow
    expect(remaining).to eq('400')
  end

  it 'does not refund quota, retry, invalidate caches, or deliver after losing the COMMIT reply', :aggregate_failures do
    lose_commit_reply_after(Relationships::Follows::Queries::Insert)
    expect_cache_unchanged

    expect { request_follow }.to raise_error(Mastodon::Persistence::ConnectionFailed, 'lost follow COMMIT acknowledgement')

    expect(follow).to be_present
    expect_counts(1)
    expect(remaining).to eq('399')
    expect_no_follow_jobs

    request_follow

    expect(response).to have_http_status(:ok)
    expect_counts(1)
    expect(remaining).to eq('399')
    expect_no_follow_jobs
  end

  it 'does not retry an option update after losing its COMMIT reply', :aggregate_failures do
    previous = actor.follow!(target)
    lose_commit_reply_after(Relationships::Follows::Queries::UpdateAll)
    expect(Relationships::Follows::Queries::Insert).not_to receive(:call)
    expect_cache_unchanged

    expect { request_follow(notify: true) }.to raise_error(Mastodon::Persistence::ConnectionFailed, 'lost follow COMMIT acknowledgement')

    expect(follow).to have_attributes(id: previous.id, notify: true)
    expect_counts(1)
    expect(remaining).to eq('400')
    expect_no_follow_jobs
  end

  it 'publishes only after the enclosing transaction commits', :aggregate_failures do
    headers
    target

    Follow.transaction do
      request_follow

      expect(response).to have_http_status(:ok)
      expect(follow).to be_present
      expect_no_follow_jobs
    end

    expect_single_winner_delivery(follow.id)
    expect_counts(1)
  end

  it 'does not publish when an outer transaction rolls back', :aggregate_failures do
    # Establish both fixtures outside the transaction under test.
    headers
    target
    Follow.transaction do
      request_follow

      expect(response).to have_http_status(:ok)
      expect(follow).to be_present
      expect_counts(1)
      expect(remaining).to eq('399')
      expect_no_follow_jobs
      raise Mastodon::Persistence::Rollback
    end

    expect_no_follow
    expect(remaining).to eq('400')
  end

  it 'uses the edge committed before the persistence finder without charging or delivering again', :aggregate_failures do
    winner = nil
    request_thread
    lookups = 0
    allow(Follow).to receive(:find_pair).and_wrap_original do |find, *args|
      if request_thread == Thread.current
        lookups += 1
        winner = commit_winner if lookups == 2
      end
      find.call(*args)
    end

    request_follow(notify: true)

    expect(response).to have_http_status(:ok)
    expect(follow).to have_attributes(id: winner, notify: true)
    expect_counts(1)
    expect(remaining).to eq('399')
    expect_single_winner_delivery(winner)
  end

  it 'rejects a duplicate that becomes visible to validation before inserting', :aggregate_failures do
    winner = nil
    allow(Relationships::Follows::Queries::ExistsPair).to receive(:call).and_wrap_original do |exists, db, **binds|
      winner = commit_winner if request_thread == Thread.current && !winner
      exists.call(db, **binds)
    end

    request_follow(notify: true)

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body[:error]).to include('has already been taken')
    expect(follow).to have_attributes(id: winner, notify: false)
    expect_counts(1)
    expect(remaining).to eq('399')
    expect_single_winner_delivery(winner)
  end

  it 'recovers a real pair-constraint violation without retrying or duplicating delivery', :aggregate_failures do
    winner = nil
    request_attempts = 0
    allow(Relationships::Follows::Queries::Insert).to receive(:call).and_wrap_original do |insert, db, **binds|
      if request_thread == Thread.current
        request_attempts += 1
        winner ||= commit_winner
      end
      insert.call(db, **binds)
    end

    request_follow(reblogs: false, notify: true)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(following: true, showing_reblogs: false, notifying: true)
    expect(request_attempts).to eq(1)
    expect(follow).to have_attributes(id: winner, show_reblogs: false, notify: true)
    expect_counts(1)
    expect(remaining).to eq('399')
    expect_single_winner_delivery(winner)
  end

  it 'edits an authoritative edge read once without overwriting a concurrent disjoint edit', :aggregate_failures do
    previous = actor.follow!(target, languages: ['en'])
    editor = Thread.current
    allow(Relationships::Follows::Queries::UpdateAll).to receive(:call).and_wrap_original do |update, db, **binds|
      if Thread.current == editor
        on_separate_database_connection(ApplicationRecord) do
          Follow.find(previous.id).update!(languages: ['fr'])
        end
      end
      update.call(db, **binds)
    end

    # Run the write service directly to exclude reads from rendering the API response.
    events = capture_notifications('sql.qsql') do
      FollowService.new.call(actor, target, notify: true, with_rate_limit: true)
    end
    labels = events.map { |event| event.payload[:label] }
    expect(labels.count('Relationships::Follows::Queries::FindPair')).to eq(1)
    expect(labels).not_to include('Relationships::Reads::Queries::Following')
    expect(labels).not_to include('Relationships::Follows::Queries::Insert')
    expect(follow).to have_attributes(id: previous.id, languages: ['fr'], notify: true)
    expect_counts(1)
    expect(remaining).to eq('400')
    expect_no_follow_jobs
  end

  it 'does not recreate an edge deleted while an option edit is in flight', :aggregate_failures do
    actor.follow!(target)
    allow(Relationships::Follows::Queries::UpdateAll).to receive(:call).and_wrap_original do |update, db, **binds|
      on_separate_database_connection(ApplicationRecord) { Account.find(actor.id).unfollow!(Account.find(target.id)) }
      update.call(db, **binds)
    end
    expect(Relationships::Follows::Queries::Insert).not_to receive(:call)

    request_follow(notify: true)

    expect(response).to have_http_status(:ok)
    expect_no_follow
    expect(remaining).to eq('400')
  end

  def request_follow(authorization: headers, **params)
    post "/api/v1/accounts/#{target.id}/follow", headers: authorization, params: params, as: :json
  end

  def request_thread
    @request_thread ||= Thread.current
  end

  def commit_winner
    # Resolve memoized fixtures on the request thread before the competing
    # service uses its own connection and account instances.
    actor_id = actor.id
    target_id = target.id
    on_separate_database_connection(ApplicationRecord) do
      FollowService.new.call(Account.find(actor_id), Account.find(target_id), with_rate_limit: true).id
    end
  end

  def follow
    Follow.find_pair(actor, target)
  end

  def remaining
    RateLimiter.new(actor, family: :follows).to_headers.fetch('X-RateLimit-Remaining')
  end

  def expect_counts(count)
    expect(actor.reload.following_count).to eq(count)
    expect(target.reload.followers_count).to eq(count)
  end

  def expect_no_follow
    expect(follow).to be_nil
    expect_counts(0)
    expect_no_follow_jobs
  end

  def expect_no_follow_jobs
    expect(LocalNotificationWorker.jobs).to be_empty
    expect(MergeWorker.jobs).to be_empty
    expect(ActivityPub::DeliveryWorker.jobs).to be_empty
  end

  def expect_single_winner_delivery(id)
    expect(LocalNotificationWorker.jobs.pluck('args')).to eq([[target.id, id, 'Follow', 'follow']])
    expect(MergeWorker.jobs.pluck('args')).to eq([[target.id, actor.id, 'home']])
    expect(ActivityPub::DeliveryWorker.jobs).to be_empty
  end

  def lose_commit_reply_after(query)
    expect(query).to receive(:call).once.and_wrap_original do |write, db, **binds|
      write.call(db, **binds).tap do
        connection = ApplicationRecord.connection_pool.active_connection
        lost = false
        allow(connection).to receive(:commit_db_transaction).and_wrap_original do |commit|
          commit.call.tap do
            next if lost

            lost = true
            raise Mastodon::Persistence::ConnectionFailed, 'lost follow COMMIT acknowledgement'
          end
        end
      end
    end
  end

  def expect_cache_unchanged
    allow(Rails.cache).to receive(:delete).and_call_original
    expect(Rails.cache).not_to receive(:delete).with(['relationships', actor.id, target.id])
    expect(Rails.cache).not_to receive(:delete).with(['relationships', target.id, actor.id])
    expect(Rails.cache).not_to receive(:delete).with("follow_recommendations/#{actor.id}")
  end
end
