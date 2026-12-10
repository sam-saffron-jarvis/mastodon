# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Direct followed tags API' do
  include_context 'with API authentication', oauth_scopes: 'read:follows'

  let(:path) { '/api/v1/followed_tags' }

  def read_page(request_path = path, request_headers: headers, direct: true)
    allow(NativeApiAuth).to receive(:followed_tags_request?).and_wrap_original { |predicate, request| direct && predicate.call(request) }
    get request_path, headers: request_headers
    [response.status, response.body, response.headers.values_at('Content-Type', 'Link', 'Cache-Control', 'Vary', 'WWW-Authenticate')]
  end

  def query_labels(&block)
    capture_notifications('sql.qsql', &block).map { |event| event.payload[:label] }
  end

  def expect_stock(request_path = path, **)
    stock = read_page(request_path, direct: false, **)
    expect(NativeApiAuth).not_to receive(:discriminator)
    expect(NativeApiAuth).not_to receive(:lookup)
    expect(HomeTimelineDatabase).not_to receive(:with).with(connection_owner: Tag)
    expect(read_page(request_path, **)).to eq(stock)
  end

  context 'with a configured direct pool', :clean_committed_records, use_transactional_tests: false do
    before do
      token.update!(last_used_at: Time.current)
      allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
      allow(HomeTimelineDatabase).to receive(:with).and_call_original
    end

    it 'retains the stock page inside a Rails transaction', :aggregate_failures do
      ApplicationRecord.with_connection(prevent_permanent_checkout: true) do
        ApplicationRecord.transaction(requires_new: true) do
          create_tag_follow(account: user.account)
          expect(ApplicationRecord.connection_pool.active_connection&.transaction_open?).to be(true)
          expect_stock
          expect(response).to have_http_status(:ok)
        end
      end
    end

    it 'matches the complete ordered response and relationship flags using one page lease', :aggregate_failures do
      mixed = Fabricate(:tag, name: 'MiXeD', display_name: 'MiXeD', listable: false, usable: false)
      plain = Fabricate(:tag, name: 'plain')
      other = Fabricate(:account)
      create_tag_follow(account: user.account, tag: plain)
      latest = create_tag_follow(account: user.account, tag: mixed)
      create_tag_follow(account: other)
      create_featured_tag(account: user.account, tag: mixed)
      create_featured_tag(account: other, tag: plain)
      mixed.history.add(other.id)
      ApplicationRecord.connection_pool.release_connection

      stock = nil
      expect(query_labels { stock = read_page(direct: false) }).not_to include('NativeApiAuthQueries::Discriminator', 'NativeApiAuthQueries::Lookup')
      expect(HomeTimelineDatabase).to receive(:with).with(connection_owner: Tag).once.and_call_original
      expect(HomeTimelineDatabase).to receive(:with).with(connection_owner: Doorkeeper::AccessToken).once.and_call_original
      expect(Qsql.source).not_to receive(:with)
      expect(query_labels { expect(read_page).to eq(stock) }).to eq(%w(
        NativeApiAuthQueries::RequestToken NativeApiAuthQueries::StatusCreateOwner NativeTagFollowQueries::Page
        NativeTagFollowQueries::TagIdsForTags NativeFeaturedTagQueries::TagIdsForTags
      ))
      expect(response.parsed_body).to match([
        a_hash_including('name' => 'MiXeD', 'id' => mixed.id.to_s, 'following' => true, 'featuring' => true),
        a_hash_including('name' => 'plain', 'id' => plain.id.to_s, 'following' => true, 'featuring' => false),
      ])
      expect(response).to include_pagination_headers(prev: api_v1_followed_tags_url(since_id: latest.id))
    end

    it 'uses only the page query after auth for an empty account', :aggregate_failures do
      create_tag_follow(account: Fabricate(:account))
      ApplicationRecord.connection_pool.release_connection
      stock = read_page(direct: false)

      expect(query_labels { expect(read_page).to eq(stock) }).to eq(%w(
        NativeApiAuthQueries::RequestToken NativeApiAuthQueries::StatusCreateOwner NativeTagFollowQueries::Page
      ))
      expect(response.body).to eq('[]')
      expect(response.headers['Link']).to be_nil
    end

    it 'leaves cursor, limit, query bearer, and cookie requests on the previous path', :aggregate_failures do
      low = create_tag_follow(account: user.account)
      middle = create_tag_follow(account: user.account)
      high = create_tag_follow(account: user.account)
      ApplicationRecord.connection_pool.release_connection

      expect_stock "#{path}?limit=1&min_id=#{low.id}&max_id=#{high.id}&since_id=#{high.id}"
      expect(response).to include_pagination_headers(
        prev: api_v1_followed_tags_url(limit: 1, since_id: middle.id),
        next: api_v1_followed_tags_url(limit: 1, max_id: middle.id)
      )
      expect_stock "#{path}?max_id[]=1&since_id=&min_id=abc"
      expect_stock "#{path}?access_token=#{token.token}", request_headers: {}
      expect_stock request_headers: headers.merge('Cookie' => 'followed-tags-probe=present')
    end

    it 'falls back to a complete stock page after a recoverable direct read error' do
      create_tag_follow(account: user.account)
      ApplicationRecord.connection_pool.release_connection
      stock = read_page(direct: false)
      failed = false
      allow(NativeTagFollowQueries::TagIdsForTags).to receive(:call).and_wrap_original do |query, *args, **binds|
        unless failed
          failed = true
          raise PG::QueryCanceled
        end

        query.call(*args, **binds)
      end

      expect(read_page).to eq(stock)
      expect(failed).to be true
    end

    it 'leaves replicas and prevented-write contexts on the previous path' do
      ClimateControl.modify REPLICA_DB_NAME: 'followed-tags-probe' do
        expect_stock
      end
      ActiveRecord::Base.connected_to(role: :writing, prevent_writes: true) do
        expect_stock
      end
    end

    it 'independently rejects revocation after Rack has read the token', :aggregate_failures do
      ApplicationRecord.connection_pool.release_connection
      allow(NativeApiAuth).to receive(:capture_request_token).and_wrap_original do |read, request, credential, **options|
        read.call(request, credential, **options).tap do
          ApplicationRecord.with_connection(prevent_permanent_checkout: true) do
            token.update_column(:revoked_at, Time.current)
          end
        end
      end

      candidate = nil
      expect(query_labels { candidate = read_page }).to eq(%w(NativeApiAuthQueries::RequestToken))
      expect(response).to have_http_status(:unauthorized)
      expect(response.headers['Link']).to be_nil
      expect(candidate).to eq(read_page(direct: false))
    end

    it 'preserves the scope and owner gates without reading a page', :aggregate_failures do
      token.update!(scopes: 'write:follows')
      ApplicationRecord.connection_pool.release_connection
      stock = read_page(direct: false)
      expect(query_labels { expect(read_page).to eq(stock) }).to eq(%w(NativeApiAuthQueries::RequestToken NativeApiAuthQueries::StatusCreateOwner))
      expect(response).to have_http_status(:forbidden)

      token.update!(resource_owner_id: nil, scopes: 'read:follows')
      ApplicationRecord.connection_pool.release_connection
      stock = read_page(direct: false)
      expect(query_labels { expect(read_page).to eq(stock) }).to eq(%w(NativeApiAuthQueries::RequestToken))
      expect(response).to have_http_status(:unprocessable_content)
    end

    it 'preserves an overdue token tracking write and leaves a recent token unchanged', :aggregate_failures do
      travel_to(Time.zone.at(1_800_000_000)) do
        token.update!(last_used_at: 25.hours.ago, last_used_ip: '192.0.2.1')
        user.update!(current_sign_in_at: Time.current)
        ApplicationRecord.connection_pool.release_connection
        request_headers = headers.merge('REMOTE_ADDR' => '2001:db8::21')

        expect(query_labels { read_page(request_headers:) }).to include('NativeApiAuthQueries::TrackLastUse')
        expect(response).to have_http_status(:ok)
        expect(token.reload.last_used_at).to eq(Time.current)
        expect(token.last_used_ip.to_s).to eq('2001:db8::21')
        ApplicationRecord.connection_pool.release_connection
        expect(query_labels { read_page(request_headers:) }).not_to include('NativeApiAuthQueries::TrackLastUse')
      end
    end
  end
end
