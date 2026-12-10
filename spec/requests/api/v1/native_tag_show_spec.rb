# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native tag show' do
  include_context 'with API authentication', oauth_scopes: 'read'

  let(:path) { '/api/v1/tags/caturday' }
  let(:tag) { Fabricate(:tag, name: 'caturday', display_name: 'Caturday', listable: false, usable: false) }

  def read_tag(url, request_headers)
    events = []
    observer = ->(*args) { events << args.last.slice(:endpoint, :path, :reason) }
    ActiveSupport::Notifications.subscribed(observer, 'native.web_client_read') { get url, headers: request_headers }

    [[response.status, response.body, response.headers.values_at('Link', 'ETag', 'Cache-Control', 'Vary')], events]
  end

  def expect_parity(url: path, request_headers: headers, status: 200, route: :native, reason: :supported)
    stock, stock_events = read_tag(url, request_headers)
    candidate, candidate_events = read_tag(url, request_headers.merge('X-Qsql-Native' => '1'))

    expect(stock.first).to eq(status)
    expect(stock_events).to be_empty
    expect(candidate).to eq(stock)
    expect(candidate_events).to eq(route ? [{ endpoint: :tag_show, path: route, reason: }] : [])
    JSON.parse(stock[1])
  end

  it 'returns the demo tag, viewer-only state, and seven-day Redis history even for unlistable tags' do
    travel_to(Time.utc(2026, 10, 14, 12)) do
      other = Fabricate(:account)
      create_tag_follow(tag:, account: user.account)
      create_featured_tag(tag:, account: other)
      tag.history.add(user.account_id, Time.now.utc)
      tag.history.add(other.id, Time.now.utc)

      result = expect_parity
      expect(result).to include('id' => tag.id.to_s, 'name' => 'Caturday', 'url' => tag_url(tag), 'following' => true, 'featuring' => false)
      expect(result.fetch('history').size).to eq(7)
      expect(result.fetch('history').first).to include('uses' => '2', 'accounts' => '2')

      anonymous = expect_parity(request_headers: {})
      expect(anonymous).to eq(result.except('following', 'featuring'))
      expect(response.headers['Cache-Control']).to include('public', 'max-age=15')

      create_featured_tag(tag:, account: user.account)
      expect(expect_parity(url: '/api/v1/tags/CATURDAY')).to eq(result.merge('featuring' => true))
    end
  end

  it 'renders a valid missing hashtag without persisting it' do
    expect do
      expect(expect_parity(url: '/api/v1/tags/MissingCaturday')).to include('id' => '', 'name' => 'MissingCaturday', 'following' => false, 'featuring' => false)
    end.not_to change(Tag, :count)
  end

  it 'preserves stock denial of restricted anonymous and suspended access' do
    tag

    ClimateControl.modify DISALLOW_UNAUTHENTICATED_API_ACCESS: 'true' do
      expect_parity(request_headers: {}, status: 401, route: nil)
    end

    user.account.update!(suspended_at: Time.current)
    expect_parity(status: 403, route: nil)
  end

  context 'with committed fixtures', :clean_committed_records, use_transactional_tests: false do
    before do
      allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
      token.update!(last_used_at: Time.current)
    end

    it 'uses one bearer read and preserves the full nonempty tag without hydrating it' do
      travel_to(Time.utc(2026, 12, 10, 12)) do
        token.update!(last_used_at: Time.current)
        create_tag_follow(tag:, account: user.account)
        create_featured_tag(tag:, account: user.account)
        tag.history.add(user.account_id)
        tag.history.add(user.account_id)

        stock, stock_events = read_tag(path, headers.merge('Cookie' => 'other=1'))
        expect(stock_events).to be_empty
        ApplicationRecord.connection_pool.release_connection
        expect(Tag).not_to receive(:instantiate)

        candidate = nil
        queries = capture_notifications('sql.qsql') { candidate = read_tag(path, headers) }
        expect(candidate).to eq([stock, []])
        expect(queries.map { |query| query.payload[:label] }).to include('NativeApiAuthQueries::RequestToken', 'NativeTagShowQueries::ByName')
        expect(response.parsed_body).to include(following: true, featuring: true, history: a_collection_including(a_hash_including(accounts: '1', uses: '2')))
      end
    end

    it 'uses the requested display name and normalized URL for a missing tag' do
      url = '/api/v1/tags/MissingCaturday'
      stock, = read_tag(url, headers.merge('Cookie' => 'other=1'))

      ApplicationRecord.connection_pool.release_connection
      expect { expect(read_tag(url, headers)).to eq([stock, []]) }.not_to change(Tag, :count)
      expect(response.parsed_body).to include(id: '', name: 'MissingCaturday', url: tag_url('missingcaturday'), following: false, featuring: false)
    end

    it 'falls back to stock after a recoverable direct lookup failure' do
      tag
      stock, = read_tag(path, headers.merge('Cookie' => 'other=1'))
      ApplicationRecord.connection_pool.release_connection
      expect(NativeTagShowQueries::ByName).to receive(:call).and_raise(PG::QueryCanceled)

      expect(read_tag(path, headers)).to eq([stock, []])
    end

    it 'keeps alternatives on stock without using the tag lookup' do
      tag
      ["#{path}?limit=1", '/api/v1/tags/not-a-tag'].each do |url|
        queries = capture_notifications('sql.qsql') { expect(read_tag(url, headers).last).to be_empty }
        expect(queries.map { |query| query.payload[:label] }).not_to include('NativeApiAuthQueries::RequestToken', 'NativeTagShowQueries::ByName')
      end
    end
  end

  it 'uses stock for invalid names and unsupported queries' do
    tag

    expect_parity(url: '/api/v1/tags/not-a-tag', status: 404, route: :fallback, reason: :invalid_tag)
    expect_parity(url: "#{path}?limit=1", route: :fallback, reason: :unsupported_params)
  end
end
