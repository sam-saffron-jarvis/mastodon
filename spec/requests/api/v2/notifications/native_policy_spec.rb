# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native notification policy' do
  include_context 'with API authentication', oauth_scopes: 'read:notifications write:notifications'

  let(:path) { '/api/v2/notifications/policy' }

  def read_policy(url, native: false, method: :get, request_headers: headers)
    events = []
    observer = ->(*args) { events << args.last.values_at(:endpoint, :path, :reason) }
    request_headers = request_headers.merge('X-Qsql-Native' => '1') if native
    ActiveSupport::Notifications.subscribed(observer, 'native.web_client_read') { public_send(method, url, headers: request_headers) }

    [[response.status, response.body, response.headers.values_at('Content-Type', 'Link', 'ETag', 'Cache-Control', 'Vary')], events]
  end

  def expect_parity(url: path, route: :native, reason: :supported, status: 200, **options)
    stock, stock_events = read_policy(url, **options)
    native, native_events = read_policy(url, native: true, **options)

    expect(stock.first).to eq(status)
    expect(stock_events).to be_empty
    expect(native).to eq(stock)
    expect(native_events).to eq(route ? [[:notification_policy, route, reason]] : [])
    JSON.parse(stock[1]) unless stock[1].empty?
  end

  def add_request(recipient, sender, notifications_count)
    NotificationRequest.insert_all!([{ account_id: recipient.id, from_account_id: sender.id, notifications_count: }])
  end

  it 'returns default enums without writing a policy, with a nonempty summary' do
    add_request(user.account, Fabricate(:remote_account), 8)

    expect { expect(expect_parity).to include('for_private_mentions' => 'filter', 'summary' => { 'pending_requests_count' => 1, 'pending_notifications_count' => 8 }) }
      .to_not change(NotificationPolicy, :count)
  end

  it 'serializes saved, mixed policies and excludes both suspended and deleted senders' do
    NotificationPolicy.create!(account: user.account, for_not_following: :drop, for_not_followers: :filter,
                               for_new_accounts: :filter, for_private_mentions: :accept, for_limited_accounts: :drop, for_bots: :filter)
    add_request(user.account, Fabricate(:remote_account), 2)
    add_request(user.account, Fabricate(:remote_account), 7)
    add_request(user.account, Fabricate(:remote_account, suspended: true), 42)
    add_request(user.account, Fabricate(:remote_account, requested_deletion: true), 42)
    add_request(Fabricate(:account), Fabricate(:remote_account), 42)

    expect(expect_parity).to eq({
      'for_not_following' => 'drop', 'for_not_followers' => 'filter', 'for_new_accounts' => 'filter',
      'for_private_mentions' => 'accept', 'for_limited_accounts' => 'drop', 'for_bots' => 'filter',
      'summary' => { 'pending_requests_count' => 2, 'pending_notifications_count' => 9 },
    })
  end

  it 'keeps the aggregate uncapped and matches randomized enum and count combinations' do
    random = Random.new(38_012)
    policy = NotificationPolicy.create!(account: user.account)
    senders = Account.insert_all!(Array.new(102) { |i| { username: "sender#{i}", domain: 'policy.example' } }).rows.flatten
    count = 0
    senders.each_slice(34).with_index do |batch, index|
      requests = batch.map do |sender_id|
        { account_id: user.account_id, from_account_id: sender_id, notifications_count: random.rand(0..100) }
      end
      NotificationRequest.insert_all!(requests)
      count += requests.sum { |row| row.fetch(:notifications_count) }
      policy.update!(NotificationPolicy.defined_enums.transform_values { |values| values.keys.sample(random:) })

      expect(expect_parity.fetch('summary')).to eq('pending_requests_count' => (index + 1) * 34, 'pending_notifications_count' => count)
    end
  end

  context 'with committed browser fixtures', :clean_committed_records, use_transactional_tests: false do
    before do
      allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
      user.update!(current_sign_in_at: Time.current)
      token.update!(last_used_at: Time.current)
    end

    it 'keeps the stock defaults, saved enums and sender visibility with no Rails reads', :aggregate_failures do
      add_request(user.account, Fabricate(:remote_account), 7)
      add_request(user.account, Fabricate(:remote_account, suspended: true), 42)
      add_request(user.account, Fabricate(:remote_account, requested_deletion: true), 100)
      [nil, :drop].each do |policy|
        NotificationPolicy.create!(account: user.account, for_not_following: policy) if policy
        stock, = read_policy(path, request_headers: headers.merge('Cookie' => 'other=1'))
        expect(stock.first).to eq(200)
        expect(JSON.parse(stock[1])).to include('for_not_following' => (policy || :accept).to_s, 'summary' => { 'pending_requests_count' => 1, 'pending_notifications_count' => 7 })
        ApplicationRecord.connection_pool.release_connection

        reads = capture_notifications(/\A(?:sql\.(?:active_record|qsql)|instantiation\.active_record)\z/) do
          expect(read_policy(path).first).to eq(stock)
        end
        expect(reads.map(&:name).uniq).to eq(['sql.qsql'])
        expect(reads.filter_map { |query| query.payload[:label] }).to include(
          'NativeApiAuthQueries::RequestToken', 'NativeNotificationPolicyQueries::Policy', 'NativeNotificationPolicyQueries::Summary'
        )
      end
    end
  end

  it 'keeps nonexact query/formats and HEAD on stock' do
    add_request(user.account, Fabricate(:remote_account), 10)
    %w(?limit=20 ?flag=x ?offset[]=4).each do |suffix|
      expect_parity(url: "#{path}#{suffix}", route: :fallback, reason: :unsupported_params)
    end
    expect_parity(url: "#{path}.json", status: 404, route: nil)
    expect_parity(url: "#{path}/") # Rails normalizes this trailing slash before dispatch.
    expect_parity(method: :head, route: :fallback, reason: :unsupported_method)
  end

  it 'keeps authorization and updates on stock' do
    expect_parity(request_headers: {}, route: nil, status: 401)

    events = []
    observer = ->(*args) { events << args.last[:endpoint] }
    ActiveSupport::Notifications.subscribed(observer, 'native.web_client_read') do
      put path, headers: headers.merge('X-Qsql-Native' => '1'), params: { for_bots: 'drop' }
    end
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(for_bots: 'drop')
    expect(events).to be_empty
  end
end
