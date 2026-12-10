# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native account show API' do
  include_context 'with API authentication', oauth_scopes: 'read:accounts'

  let(:account) { Fabricate(:account) }
  let(:path) { "/api/v1/accounts/#{account.id}" }

  before do
    allow(NativeApiAuth).to receive(:account_show_request?).and_wrap_original do |predicate, request|
      !@stock_show && predicate.call(request)
    end
  end

  def read_account(request_path = path, request_headers: {}, stock: false)
    @stock_show = stock
    @show_events = capture_notifications('native.polled_read') do
      get request_path, headers: { 'Accept' => 'application/json' }.merge(request_headers)
    end
    [response.status, response.parsed_body, response.headers.slice('Cache-Control', 'Vary', 'Content-Type', 'ETag')]
  end

  def show_paths
    @show_events.map { |event| event.payload.values_at(:endpoint, :path) }
  end

  it 'keeps an open Rails transaction on stock by default and preserves the explicit opt-in' do
    stock = read_account(stock: true)
    json_path = "#{path}?format=json"
    stock_json = read_account(json_path, stock: true)
    expect(stock.first).to eq(200)
    expect(stock_json.first).to eq(200)
    ApplicationRecord.transaction(requires_new: true) do
      expect(Account.exists?(account.id)).to be(true)
      expect(ApplicationRecord.connection_pool.active_connection&.transaction_open?).to be(true)
      expect(read_account).to eq(stock)
      expect(show_paths).to be_empty

      expect(read_account(json_path, request_headers: { 'X-Qsql-Native' => '1' })).to eq(stock_json)
      expect(show_paths).to eq([[:account_show, :native]])
    end
  end

  describe 'committed accounts', :clean_committed_records, use_transactional_tests: false do
    it 'matches the stock viewer-specific profile and cache policy without account SQL through AR', :aggregate_failures do
      role = Fabricate(:user_role, highlighted: true)
      account.update!(locked: true, discoverable: true, note: 'Hello!', fields: [{ name: 'Profile', value: 'https://example.com' }])
      account.user.update!(role:, settings_attributes: { noindex: true })
      token.update!(last_used_at: Time.current)
      user.account.follow!(account)

      stock = read_account(request_headers: headers, stock: true)
      expect(stock.first).to eq(200)
      expect(stock[1]).to include(noindex: true, feature_approval: include(current_user: 'automatic'), roles: [include(id: role.id.to_s)])

      sql = capture_notifications(/\Asql\.(active_record|qsql)\z/) do
        expect(read_account(request_headers: headers)).to eq(stock)
      end
      expect(show_paths).to eq([[:account_show, :native]])
      labels = sql.map { |event| event.payload[:label] }
      expect(labels).to include('NativeTimelineAccountQueries::SingleProfile')
      expect(labels).not_to include('NativeTimelineAccountQueries::Settings')
      ar_queries = sql.filter_map { |event| event.payload[:sql] if event.name == 'sql.active_record' }
      expect(ar_queries).not_to include(a_string_matching(/\b(?:FROM|JOIN)\s+"?(?:accounts|users|user_roles|oauth_access_tokens)\b/i))
    end

    it 'matches the public cache policy, the cached noindex default, and remote payloads' do
      Setting.noindex = true
      # Stock serves the cached setting even if the database row has changed.
      Setting.where(var: 'noindex').update_all(value: false.to_yaml)
      remote = Fabricate(:remote_account)
      [path, "/api/v1/accounts/#{remote.id}"].each do |request_path|
        stock = read_account(request_path, stock: true)
        expect(stock.first).to eq(200)
        expect(stock[1][:noindex]).to be(true) if request_path == path
        expect(stock.last).to include('cache-control' => a_string_including('public'), 'vary' => a_string_including('Authorization'))
        expect(read_account(request_path)).to eq(stock)
        expect(show_paths).to eq([[:account_show, :native]])
      end
    end

    it 'matches stock missing responses for deleted, unapproved, unconfirmed, and absent accounts' do
      deleted = Fabricate(:account, requested_deletion: true)
      unapproved = Fabricate(:account).tap { |target| target.user.update_column(:approved, false) }
      unconfirmed = Fabricate(:account).tap { |target| target.user.update_column(:confirmed_at, nil) }

      [deleted.id, unapproved.id, unconfirmed.id, 2**63 - 1].each do |id|
        request_path = "/api/v1/accounts/#{id}"
        stock = read_account(request_path, stock: true)
        expect(stock.first).to eq(404)
        expect(read_account(request_path)).to eq(stock)
        expect(show_paths).to eq([[:account_show, :native]])
      end
    end

    it 'keeps suspended profiles redacted and delegates moved and invalidated handles to stock' do
      suspended = Fabricate(:account, suspended: true, note: 'Redacted bio', display_name: 'Redacted name')
      moved = Fabricate(:account, moved_to_account: account)
      invalid = Fabricate(:remote_account).tap(&:invalidate_username!)

      [[suspended, :native], [moved, :fallback], [invalid, :fallback]].each do |target, route|
        request_path = "/api/v1/accounts/#{target.id}"
        stock = read_account(request_path, stock: true)
        expect(stock.first).to eq(200)
        expect(read_account(request_path)).to eq(stock)
        expect(show_paths).to eq([[:account_show, route]])
      end
    end

    it 'lets the stock serializer create Everyone when needed', :aggregate_failures do
      request_path = path
      everyone_id = UserRole::EVERYONE_ROLE_ID
      saved = UserRole.find_by(id: everyone_id)&.attributes
      UserRole.where(id: everyone_id).delete_all

      expect { read_account(request_path) }.to change { UserRole.exists?(everyone_id) }.from(false).to(true)
      expect(response).to have_http_status(:ok)
      expect(show_paths).to eq([[:account_show, :fallback]])
    ensure
      UserRole.upsert(saved) if saved
    end

    it 'leaves noncanonical paths and ambiguous parameters on stock, even with the render opt-in' do
      ["#{path}/", "#{path}x", "#{path}?id[]=#{account.id}", "#{path}?format=json&format=json"].each do |request_path|
        stock = read_account(request_path, stock: true)
        expect(read_account(request_path, request_headers: { 'X-Qsql-Native' => '1' })).to eq(stock)
        expect(show_paths).to eq([[:account_show, :fallback]])
      end
    end
  end
end
