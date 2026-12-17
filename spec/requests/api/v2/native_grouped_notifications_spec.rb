# frozen_string_literal: true

require 'rails_helper'
require_relative '../../../fixtures/native_grouped_notifications'

RSpec.describe 'Grouped notification pages' do
  include_context 'with API authentication', oauth_scopes: 'read:notifications'

  include NativeGroupedNotificationsFixture

  let!(:rows) { build_grouped_notification_candidates(user.account) }
  let(:spa_params) { { grouped_types: %w(favourite reblog), exclude_types: %w(follow_request) } }
  let(:captured_spa_params) { 'grouped_types%5B%5D=favourite&grouped_types%5B%5D=reblog&grouped_types%5B%5D=follow&exclude_types%5B%5D=follow_request' }

  def read_notifications(params, extra_headers: {})
    get '/api/v2/notifications', headers: headers.merge(extra_headers), params: params
    [response.status, response.body, response.headers['Link']]
  end

  def page(params, status: 200, extra_headers: {})
    read_notifications(params, extra_headers:)
    expect(response).to have_http_status(status)
    JSON.parse(response.body)
  end

  it 'keeps the complete REST expansion, including partial senders and report data' do
    expected = nil
    allow(REST::Timeline).to receive(:new).and_wrap_original do |build, viewer, relationships, **options|
      renderer = build.call(viewer, relationships, **options)
      allow(renderer).to receive(:notifications).and_wrap_original do |render, groups|
        serializer = REST::DedupNotificationGroupSerializer.new(groups, **options, relationships:, scope: viewer, scope_name: :current_user, home_status_page: true)
        expected = ActiveSupport::JSON.encode(serializer.serializable_hash, escape: false)
        render.call(groups)
      end
      renderer
    end

    read_notifications(spa_params.merge(expand_accounts: 'partial_avatars'))

    expect(response).to have_http_status(:ok)
    expect(response.body).to eq(expected)
  end

  it 'reads grouped metadata directly while retaining the standard serializer' do
    events = capture_notifications('sql.qsql') { read_notifications({ grouped_types: %w(favourite) }) }

    expect(events.map { |event| event.payload[:label] }).to include('GroupedNotificationPage::Queries::GroupDetails[inclusive]')
    group = response.parsed_body[:notification_groups].find { |entry| entry[:type] == 'favourite' }
    expect(group[:notifications_count]).to eq(5)
  end

  it 'renders a local sender’s highlighted Everyone role without changing the permission checks' do
    everyone = UserRole.everyone
    everyone.update!(highlighted: true)
    sender = Fabricate(:user, role: nil).account
    other = Fabricate(:user, role: nil, settings_attributes: { 'noindex' => false }).account
    Setting['noindex'] = true
    [sender, other].each do |account|
      candidate_notification(user.account, :follow, Fabricate(:follow, account:, target_account: user.account))
    end

    read_notifications({})

    accounts = response.parsed_body[:accounts].index_by { |account| account[:id] }
    expect(accounts.fetch(sender.id.to_s)).to include(roles: [include(id: everyone.id.to_s)], noindex: true)
    expect(accounts.fetch(other.id.to_s)).to include(noindex: false)
  end

  it 'runs the SPA grouping and exclusions with full and partial accounts' do
    full = page(captured_spa_params)
    partial = page(spa_params.merge(expand_accounts: 'partial_avatars'))
    expect(full).to_not have_key('partial_accounts')
    expect(full.fetch('notification_groups').pluck('type')).to eq(%w(admin.report admin.sign_up admin.sign_up favourite follow))
    expect(partial.fetch('partial_accounts')).to_not be_empty
    expect(partial.fetch('notification_groups').pluck('type')).to eq(%w(admin.report admin.sign_up admin.sign_up favourite follow follow))
    expect(partial.fetch('statuses').pluck('id')).to eq([rows[:first_favourite].activity.status_id.to_s])
  end

  it 'filters raw types before the limit and preserves historically filtered and unavailable senders in group summaries' do
    params = { types: %w(favourite follow admin.report), exclude_types: %w(follow), grouped_types: %w(favourite), since_id: rows[:first_favourite].id }
    types = ->(groups) { groups.index_by { |group| group.fetch('type') } }
    groups = types.call(page(params).fetch('notification_groups'))
    favourite = groups.fetch('favourite')
    expect(favourite).to include(
      'notifications_count' => 5,
      'page_min_id' => rows[:suspended_favourite].id.to_s,
      'sample_account_ids' => rows.values_at(:deleted_favourite, :filtered_favourite, :second_favourite, :suspended_favourite, :first_favourite).map { |row| row.from_account_id.to_s }
    )

    visible = { types: %w(favourite), include_filtered: '1', limit: 1 }
    expect(page(visible).dig('notification_groups', 0, 'page_max_id')).to eq(rows[:filtered_favourite].id.to_s)
    expect(page(visible.merge(include_filtered: '0')).dig('notification_groups', 0, 'page_max_id')).to eq(rows[:second_favourite].id.to_s)
  end

  it 'keeps exclusive cursor boundaries and pagination links when grouping', :aggregate_failures do
    params = spa_params.merge(grouped_types: %w(favourite reblog follow), expand_accounts: 'full', limit: 2)
    expect(page(params.merge(max_id: rows[:legacy_follow].id)).fetch('notification_groups').pluck('group_key')).to eq(%w(favourite-candidate follow-candidate))
    expect(response.headers['Link']).to include("max_id=#{rows[:second_follow].id}", "min_id=#{rows[:second_favourite].id}")

    ascending = params.merge(min_id: rows[:first_favourite].id, max_id: rows[:legacy_follow].id, since_id: rows[:report].id)
    expect(page(ascending).fetch('notification_groups').pluck('group_key')).to eq(%w(favourite-candidate follow-candidate))
    expect(response.headers['Link']).to include("max_id=#{rows[:first_follow].id}", "min_id=#{rows[:second_favourite].id}")
  end

  it 'uses direct page selection for ordinary requests and returns forward pages newest first' do
    events = capture_notifications('sql.qsql') do
      read_notifications({ min_id: rows[:first_favourite].id, limit: 2, types: %w(follow), grouped_types: %w(unknown) })
    end

    expect(events.map { |event| event.payload[:label] }).to include('GroupedNotificationPage::Queries::Page[after,ascending,filter_types,group_types,unfiltered]')
    expect(response.parsed_body[:notification_groups].pluck(:page_max_id)).to eq(rows.values_at(:second_follow, :first_follow).map { |row| row.id.to_s })
  end

  it 'uses the type allowlist only when narrowing the stock set and the decoded type only when building groups' do
    groups = page({ grouped_types: %w(follow) }).fetch('notification_groups')
    expect(groups.pluck('group_key').count('follow-candidate')).to eq(2)
    narrowed = page({ types: %w(follow), grouped_types: %w(follow) }).fetch('notification_groups')
    expect(narrowed.pluck('group_key')).to eq(['follow-candidate'])
    ungrouped = page({ types: %w(follow), grouped_types: %w(future_type) }).fetch('notification_groups')
    expect(ungrouped.pluck('group_key')).to eq(rows.values_at(:second_follow, :first_follow).map { |row| "ungrouped-#{row.id}" })
    expect(page({ types: %w(future_type) }).fetch('notification_groups')).to be_empty
    expect(page({ limit: 0 }).fetch('notification_groups')).to be_empty
  end

  it 'serializes localized capability-dependent fallback HTML in the stock key order' do
    params = { grouped_types: %w(favourite admin.sign_up), expand_accounts: 'partial_avatars' }
    groups = page(params.merge(supported_types: %w(favourite)), extra_headers: { 'Accept-Language' => 'fr' }).fetch('notification_groups').index_by { |group| group.fetch('type') }
    expect(groups.fetch('admin.sign_up')).to include('notifications_count' => 2)
    expect(groups.fetch('admin.sign_up').dig('fallback', 'title')).to include('class="u-url mention"')
    expect(groups.fetch('admin.report').dig('fallback', 'title')).to include('class="u-url mention"')
    expect(groups.fetch('favourite')).to_not have_key('fallback')

    groups = page(params.merge(supported_types: %w(admin.sign_up admin.report))).fetch('notification_groups')
    expect(groups.flat_map(&:keys)).to_not include('fallback')

    rows[:report].activity.delete
    report = page(params.merge(supported_types: %w(favourite))).fetch('notification_groups').find { |group| group['type'] == 'admin.report' }
    expect(report).to include('report' => nil)
    expect(report).to_not have_key('fallback')
  end

  it 'batches reports and their collection IDs and renders target statistics with the Rails serializers', :aggregate_failures do
    report = rows[:report].activity
    target = report.target_account
    target.account_stat.update!(followers_count: 7, following_count: -2, statuses_count: 3, last_status_at: Time.utc(2025, 2, 6, 10))
    collection = Fabricate(:collection, account: target)
    2.times { CollectionReport.create!(report_id: report.id, collection_id: collection.id) }
    report.change_reason!(category: :spam)
    travel_to(Time.utc(2025, 2, 7)) { report.resolve!(user.account) }

    other_report = Fabricate(:report, account: report.account)
    other_report.target_account.account_stat.destroy! if other_report.target_account.account_stat.persisted?
    candidate_notification(user.account, :'admin.report', other_report)

    events = capture_notifications(/\Asql\.(?:active_record|qsql)\z/) do
      read_notifications({ types: %w(admin.report), supported_types: %w(favourite), expand_accounts: 'partial_avatars' })
    end
    direct, legacy = events.partition { |event| event.name == 'sql.qsql' }

    expect(response).to have_http_status(200)
    expect(direct.count { |event| event.payload[:label] == 'GroupedNotificationPage::Queries::Reports' }).to eq(1)
    expect(legacy.map { |event| event.payload[:sql] }.grep(/(?:FROM|JOIN) "(?:reports|collection_reports|account_stats)"/)).to be_empty

    newest, original = response.parsed_body[:notification_groups]
    expect(original.dig(:fallback, :title)).to include('class="u-url mention"')
    expect(original[:report]).to include(
      id: report.id.to_s, collection_ids: [collection.id.to_s, collection.id.to_s], category: 'spam', forwarded: false,
      action_taken: true, action_taken_at: match_api_datetime_format, rule_ids: nil,
      target_account: include(id: target.id.to_s, followers_count: 7, following_count: 0, statuses_count: 3, last_status_at: '2025-02-06')
    )
    expect(newest[:report]).to include(
      id: other_report.id.to_s, collection_ids: [], action_taken: false,
      target_account: include(followers_count: 0, following_count: 0, statuses_count: 0, last_status_at: nil)
    )
  end

  it 'skips the report query on pages with no report notifications' do
    events = capture_notifications('sql.qsql') do
      read_notifications({ types: %w(follow) })
    end

    expect(events.map { |event| event.payload[:label] }).not_to include('GroupedNotificationPage::Queries::Reports')
  end

  it 'batches only visible quote bodies on the rendering role', :aggregate_failures do
    visible = Fabricate.times(2, :quote, state: :accepted)
    hidden = Fabricate(:quote, state: :accepted)
    hidden.quoted_status.account.block!(user.account)
    pending = Fabricate(:quote, state: :pending)
    nested = Fabricate(:quote, status: visible.first.quoted_status, state: :accepted)
    blocked = Fabricate(:quote, status: visible.last.quoted_status, state: :accepted)
    blocked.quoted_status.account.block!(user.account)
    [*visible, hidden, pending].each { |quote| candidate_notification(user.account, :quote, quote) }

    batches = []
    allow(HomeStatusPageQueries::Payloads).to receive(:call).and_wrap_original do |query, db, **params|
      batches << params.fetch(:ids)
      query.call(db, **params)
    end
    statuses = page({ types: %w(quote) }).fetch('statuses').index_by { |entry| entry.fetch('id') }
    expect(batches.size).to eq(2)
    expect(batches.last).to match_array(visible.map(&:quoted_status_id))
    visible.each do |quote|
      expect(statuses.dig(quote.status_id.to_s, 'quote', 'quoted_status', 'id')).to eq(quote.quoted_status_id.to_s)
    end
    expect(statuses.dig(visible.first.status_id.to_s, 'quote', 'quoted_status', 'quote', 'quoted_status_id')).to eq(nested.quoted_status_id.to_s)
    expect(statuses.dig(visible.last.status_id.to_s, 'quote', 'quoted_status', 'quote')).to eq('state' => 'unauthorized', 'quoted_status_id' => nil)
    expect(statuses.dig(hidden.status_id.to_s, 'quote')).to include('state' => 'unauthorized', 'quoted_status' => nil)
    expect(statuses.dig(pending.status_id.to_s, 'quote')).to include('state' => 'pending', 'quoted_status' => nil)
  end

  context 'with a poll notification' do
    let(:poll_owner) { Fabricate(:remote_account, domain: 'poll-render.example') }
    let(:poll_params) { { types: %w(poll) } }
    let(:poll) do
      status = Fabricate(:status, account: user.account)
      Fabricate(:poll, status:, account: poll_owner, options: ['First :grouped_warm:', 'Second :grouped_cold:']).tap do |record|
        StatusFixture.write_row(status, poll_id: record.id)
        candidate_notification(user.account, :poll, record)
      end
    end

    it 'uses the render source for the actual poll owner, cache misses and fresh viewer votes', :aggregate_failures do
      warm = Fabricate(:custom_emoji, domain: poll_owner.domain, shortcode: 'grouped_warm')
      cold = Fabricate(:custom_emoji, domain: poll_owner.domain, shortcode: 'grouped_cold', visible_in_picker: false)
      Fabricate(:poll_vote, poll:, choice: 0)
      EntityCache.instance.emoji([warm.shortcode], poll_owner.domain)
      cold_key = EntityCache.instance.to_key(:emoji, cold.shortcode, poll_owner.domain)
      Rails.cache.delete(cold_key)
      allow(GroupedNotificationPollReads).to receive(:with).and_call_original

      labels = capture_notifications(/\Asql\.qsql(?:\.entity_cache)?\z/) { read_notifications(poll_params) }.map { |event| event.payload[:label] }
      expect(response.parsed_body.dig(:statuses, 0, :poll)).to include(voted: false, own_votes: [], emojis: [include(shortcode: warm.shortcode), include(shortcode: cold.shortcode, visible_in_picker: false)])
      expect(labels.grep(/RenderPolls|PollVoteQueries::(?:Voted|Choices)|EntityCacheQueries::Emojis\[remote\]/)).to contain_exactly('GroupedNotificationPage::Queries::RenderPolls', 'EntityCacheQueries::Emojis[remote]')
      expect(Rails.cache.read(cold_key)).to include('id' => cold.id, 'visible_in_picker' => false)
      expect(GroupedNotificationPollReads).to have_received(:with).with(connection_owner: CustomEmoji).once
      expect(GroupedNotificationPollReads).to have_received(:with).with(connection_owner: ApplicationRecord).once

      Fabricate(:poll_vote, poll:, account: user.account, choice: 1)
      labels = capture_notifications('sql.qsql.entity_cache') { read_notifications(poll_params) }.map { |event| event.payload[:label] }
      expect(labels).to_not include('EntityCacheQueries::Emojis[remote]')
      expect(response.parsed_body.dig(:statuses, 0, :poll)).to include(voted: true, own_votes: [1])
    end

    it 'batches viewer ballots, preserves implicit owner votes and defers unordered multiple choices', :aggregate_failures do
      poll.multiple = true
      poll.save!
      [1, 0].each { |choice| Fabricate(:poll_vote, poll:, account: user.account, choice:) }
      expected = poll.own_votes(user.account)
      status = Fabricate(:status, account: user.account)
      mine = Fabricate(:poll, status:, account: user.account)
      StatusFixture.write_row(status, poll_id: mine.id)
      candidate_notification(user.account, :poll, mine)

      labels = capture_notifications('sql.qsql') { read_notifications(poll_params) }.map { |event| event.payload[:label] }
      expect(labels.grep(/RenderPolls|PollVoteQueries::(?:Voted|Choices)/)).to contain_exactly('GroupedNotificationPage::Queries::RenderPolls', 'PollVoteQueries::Choices')
      expect(response.parsed_body[:statuses].pluck(:poll)).to match([
        include(id: mine.id.to_s, voted: true, own_votes: []),
        include(id: poll.id.to_s, voted: true, own_votes: expected),
      ])
    end

    it 'uses the poll owner’s emoji domain when two polls share an owner', :aggregate_failures do
      Fabricate(:custom_emoji, domain: poll_owner.domain, shortcode: 'grouped_warm')
      original = poll
      status = Fabricate(:status, account: user.account)
      other = Fabricate(:poll, status:, account: poll_owner, options: ['Other :grouped_warm:', 'Second'])
      StatusFixture.write_row(status, poll_id: other.id)
      candidate_notification(user.account, :poll, other)

      statuses = page(poll_params).fetch('statuses')

      expect(statuses.map { |entry| entry.dig('poll', 'id') }).to eq([other.id.to_s, original.id.to_s])
      expect(statuses.map { |entry| entry.dig('poll', 'emojis').pluck('shortcode') }).to eq([['grouped_warm'], ['grouped_warm']])
    end
  end

  it 'honors filtered notifications written by the notification policy' do
    viewer = user.account
    NotificationPolicy.create!(account: viewer, for_not_following: :filter)
    mention = Fabricate(:mention, account: viewer)
    NotifyService.new.call(viewer, :mention, mention)
    notification = Notifications.for_activity(mention)
    expect(notification.account_id).to eq(viewer.id)
    expect(notification).to be_filtered

    expect(page({ types: %w(mention) }).fetch('notification_groups')).to be_empty
    expect(page({ types: %w(mention), include_filtered: 'true' }).dig('notification_groups', 0, 'page_max_id')).to eq(notification.id.to_s)
  end

  it 'ignores unknown params and the retired experiment header but still validates expansion', :aggregate_failures do
    params = { limit: 2 }
    ordinary = read_notifications(params)
    expect(ordinary.first).to eq(200)
    expect(read_notifications(params.merge(foo: 'bar', types: 'favourite'), extra_headers: { 'X-Qsql-Native' => '1' })).to eq(ordinary)
    expect(page({ expand_accounts: 'unexpected' }, status: 400)).to include('error' => /Invalid value for 'expand_accounts'/)

    candidate_notification(user.account, :annual_report, Fabricate(:generated_annual_report, account: user.account))
    expect(page({}).dig('notification_groups', 0, 'type')).to eq('annual_report')
  end

  it 'treats cursors outside bigint as exclusive boundaries, not query errors', :aggregate_failures do
    params = spa_params.merge(limit: 5)
    expect(page(params.merge(max_id: 2**63)).fetch('notification_groups')).to eq(page(params).fetch('notification_groups'))
    expect(page(params.merge(since_id: -(2**63) - 1)).fetch('notification_groups')).to eq(page(params).fetch('notification_groups'))
    expect(page(params.merge(min_id: 2**63)).fetch('notification_groups')).to be_empty
    expect(page(params.merge(max_id: -(2**63))).fetch('notification_groups')).to be_empty
  end

  it 'fetches grouped samples and individual senders together, without changing their order' do
    events = capture_notifications('sql.qsql') do
      read_notifications({ types: %w(follow admin.sign_up), grouped_types: %w(follow) })
    end

    expect(response).to have_http_status(:ok)
    groups = response.parsed_body[:notification_groups]
    expect(groups.pluck(:type)).to eq(%w(admin.sign_up admin.sign_up follow))
    expect(groups.last[:sample_account_ids]).to eq(rows.values_at(:legacy_follow, :second_follow, :first_follow).map { |item| item.from_account_id.to_s })
    expect(response.parsed_body[:accounts].pluck(:id)).to eq(groups.flat_map { |group| group[:sample_account_ids] }.uniq)
    expect(events.count { |event| event.payload[:label] == 'NativeTimelineAccountQueries::PageAuthors' }).to eq(1)
  end

  it 'projects ordinary occurrences and only loads the historical sample of grouped senders' do
    expect(Notification).not_to receive(:new)
    events = capture_notifications('sql.qsql') do
      read_notifications({ types: %w(follow), grouped_types: %w(follow) })
    end

    expect(response).to have_http_status(200)
    expect(events.filter_map { |event| event.payload[:label] }.grep(/Authors$/)).to eq(['NativeTimelineAccountQueries::PageAuthors'])
    group = response.parsed_body[:notification_groups].sole
    expect(group[:sample_account_ids]).to eq(rows.values_at(:second_follow, :first_follow).map { |item| item.from_account_id.to_s })
  end

  it 'projects both a reaction and its target without fetching a writable notification, post or counters' do
    target_id = rows[:first_favourite].activity.status_id
    expect(Notification).not_to receive(:new)
    [Status, StatusStat].each { |model| expect(model).not_to receive(:instantiate) }

    result = page({ types: %w(favourite), grouped_types: %w(favourite) })

    expect(result.fetch('statuses').sole.fetch('id')).to eq(target_id.to_s)
    expect(result.fetch('notification_groups').sole.fetch('status_id')).to eq(target_id.to_s)
  end
end
