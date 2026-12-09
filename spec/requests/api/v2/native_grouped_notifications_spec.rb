# frozen_string_literal: true

require 'rails_helper'
require_relative '../../../fixtures/native_grouped_notifications'

RSpec.describe 'Native grouped notifications' do
  include_context 'with API authentication', oauth_scopes: 'read:notifications'

  include NativeGroupedNotificationsFixture

  let!(:rows) { build_grouped_notification_candidates(user.account) }
  let(:spa_params) { { grouped_types: %w(favourite reblog), exclude_types: %w(follow_request) } }
  let(:captured_spa_params) { 'grouped_types%5B%5D=favourite&grouped_types%5B%5D=reblog&grouped_types%5B%5D=follow&exclude_types%5B%5D=follow_request' }

  def read_notifications(params, native: false, extra_headers: {})
    request_headers = headers.merge(extra_headers)
    request_headers['X-Qsql-Native'] = '1' if native
    dispatches = []
    observer = ->(*args) { dispatches << args.last.values_at(:endpoint, :path, :reason) }
    ActiveSupport::Notifications.subscribed(observer, 'native.web_client_read') do
      get '/api/v2/notifications', headers: request_headers, params:
    end
    [response.status, response.body, response.headers['Link'], dispatches]
  end

  def expect_parity(params, path: :native, reason: :supported, status: 200, extra_headers: {})
    stock = read_notifications(params, extra_headers:)
    expect(stock.first).to eq(status)
    expect(stock.last).to be_empty
    expect(read_notifications(params, native: true, extra_headers:)).to eq(stock.first(3) + [[[:notifications, path, reason]]])
    JSON.parse(stock[1])
  end

  it 'reads grouped metadata directly while retaining the standard serializer' do
    events = capture_notifications('sql.qsql') { read_notifications({ grouped_types: %w(favourite) }) }

    expect(events.map { |event| event.payload[:label] }).to include('NativeNotificationQueries::GroupDetails[inclusive]')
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
    full = expect_parity(captured_spa_params)
    partial = expect_parity(spa_params.merge(expand_accounts: 'partial_avatars'))
    expect(full).to_not have_key('partial_accounts')
    expect(full.fetch('notification_groups').pluck('type')).to eq(%w(admin.report admin.sign_up admin.sign_up favourite follow))
    expect(partial.fetch('partial_accounts')).to_not be_empty
    expect(partial.fetch('notification_groups').pluck('type')).to eq(%w(admin.report admin.sign_up admin.sign_up favourite follow follow))
    expect(partial.fetch('statuses').pluck('id')).to eq([rows[:first_favourite].activity.status_id.to_s])
  end

  it 'filters raw types before the limit and preserves historically filtered and unavailable senders in group summaries' do
    params = { types: %w(favourite follow admin.report), exclude_types: %w(follow), grouped_types: %w(favourite), since_id: rows[:first_favourite].id }
    types = ->(groups) { groups.index_by { |group| group.fetch('type') } }
    groups = types.call(expect_parity(params).fetch('notification_groups'))
    favourite = groups.fetch('favourite')
    expect(favourite).to include(
      'notifications_count' => 5,
      'page_min_id' => rows[:suspended_favourite].id.to_s,
      'sample_account_ids' => rows.values_at(:deleted_favourite, :filtered_favourite, :second_favourite, :suspended_favourite, :first_favourite).map { |row| row.from_account_id.to_s }
    )

    visible = { types: %w(favourite), include_filtered: '1', limit: 1 }
    expect(expect_parity(visible).dig('notification_groups', 0, 'page_max_id')).to eq(rows[:filtered_favourite].id.to_s)
    expect(expect_parity(visible.merge(include_filtered: '0')).dig('notification_groups', 0, 'page_max_id')).to eq(rows[:second_favourite].id.to_s)
  end

  it 'retains both cursor directions and Link bytes with filtered and grouped types' do
    params = spa_params.merge(grouped_types: %w(favourite reblog follow), expand_accounts: 'full', limit: 2)
    expect(expect_parity(params.merge(max_id: rows[:legacy_follow].id)).fetch('notification_groups').pluck('group_key')).to eq(%w(favourite-candidate follow-candidate))
    ascending = params.merge(min_id: rows[:first_favourite].id, max_id: rows[:legacy_follow].id, since_id: rows[:report].id)
    expect(expect_parity(ascending).fetch('notification_groups').pluck('group_key')).to eq(%w(favourite-candidate follow-candidate))
  end

  it 'uses direct page selection for ordinary requests and returns forward pages newest first' do
    events = capture_notifications('sql.qsql') do
      read_notifications({ min_id: rows[:first_favourite].id, limit: 2, types: %w(follow), grouped_types: %w(unknown) })
    end

    expect(events.map { |event| event.payload[:label] }).to include('NativeNotificationQueries::Page[after,ascending,filter_types,group_types,unfiltered]')
    expect(response.parsed_body[:notification_groups].pluck(:page_max_id)).to eq(rows.values_at(:second_follow, :first_follow).map { |row| row.id.to_s })
  end

  it 'uses the type allowlist only when narrowing the stock set and the decoded type only when building groups' do
    groups = expect_parity({ grouped_types: %w(follow) }).fetch('notification_groups')
    expect(groups.pluck('group_key').count('follow-candidate')).to eq(2)
    narrowed = expect_parity({ types: %w(follow), grouped_types: %w(follow) }).fetch('notification_groups')
    expect(narrowed.pluck('group_key')).to eq(['follow-candidate'])
    ungrouped = expect_parity({ types: %w(follow), grouped_types: %w(future_type) }).fetch('notification_groups')
    expect(ungrouped.pluck('group_key')).to eq(rows.values_at(:second_follow, :first_follow).map { |row| "ungrouped-#{row.id}" })
    expect(expect_parity({ types: %w(future_type) }).fetch('notification_groups')).to be_empty
    expect(expect_parity({ limit: 0 }).fetch('notification_groups')).to be_empty
  end

  it 'serializes localized capability-dependent fallback HTML in the stock key order' do
    params = { grouped_types: %w(favourite admin.sign_up), expand_accounts: 'partial_avatars' }
    groups = expect_parity(params.merge(supported_types: %w(favourite)), extra_headers: { 'Accept-Language' => 'fr' }).fetch('notification_groups').index_by { |group| group.fetch('type') }
    expect(groups.fetch('admin.sign_up')).to include('notifications_count' => 2)
    expect(groups.fetch('admin.sign_up').dig('fallback', 'title')).to include('class="u-url mention"')
    expect(groups.fetch('admin.report').dig('fallback', 'title')).to include('class="u-url mention"')
    expect(groups.fetch('favourite')).to_not have_key('fallback')

    groups = expect_parity(params.merge(supported_types: %w(admin.sign_up admin.report))).fetch('notification_groups')
    expect(groups.flat_map(&:keys)).to_not include('fallback')

    rows[:report].activity.delete
    report = expect_parity(params.merge(supported_types: %w(favourite))).fetch('notification_groups').find { |group| group['type'] == 'admin.report' }
    expect(report).to include('report' => nil)
    expect(report).to_not have_key('fallback')
  end

  it 'honors filtered notifications written by the notification policy' do
    viewer = user.account
    NotificationPolicy.create!(account: viewer, for_not_following: :filter)
    mention = Fabricate(:mention, account: viewer)
    NotifyService.new.call(viewer, :mention, mention)
    notification = viewer.notifications.find_by!(activity: mention)
    expect(notification).to be_filtered

    expect(expect_parity({ types: %w(mention) }).fetch('notification_groups')).to be_empty
    expect(expect_parity({ types: %w(mention), include_filtered: 'true' }).dig('notification_groups', 0, 'page_max_id')).to eq(notification.id.to_s)
  end

  it 'falls back for unknown parameter shapes and unsupported rows' do
    expect_parity({ foo: 'bar' }, path: :fallback, reason: :unsupported_params)
    expect_parity({ types: 'favourite' }, path: :fallback, reason: :unsupported_params)
    expect_parity({ expand_accounts: 'unexpected' }, path: :fallback, reason: :unsupported_params, status: 400)

    candidate_notification(user.account, :annual_report, Fabricate(:generated_annual_report, account: user.account))
    expect(expect_parity({}, path: :fallback, reason: :unsupported_type).dig('notification_groups', 0, 'type')).to eq('annual_report')
  end
end
