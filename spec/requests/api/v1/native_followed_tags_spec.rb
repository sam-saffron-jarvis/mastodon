# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Followed tags API' do
  include_context 'with API authentication', oauth_scopes: 'read:follows'

  let(:path) { '/api/v1/followed_tags' }

  def read_page(request_path = path, request_headers: headers)
    get request_path, headers: request_headers
    [response.status, response.body, response.headers.values_at('Content-Type', 'Link', 'Cache-Control', 'Vary', 'WWW-Authenticate')]
  end

  def query_labels(&block)
    capture_notifications('sql.qsql', &block).map { |event| event.payload[:label] }
  end

  def page_queries(&block)
    query_labels(&block).grep(/TagFollows::|NativeFeaturedTagQueries::/)
  end

  context 'with committed records', :clean_committed_records, use_transactional_tests: false do
    before { token.update!(last_used_at: Time.current) }

    it 'sees uncommitted follows inside a Rails transaction', :aggregate_failures do
      ApplicationRecord.with_connection(prevent_permanent_checkout: true) do
        ApplicationRecord.transaction(requires_new: true) do
          follow = create_tag_follow(account: user.account)
          expect(ApplicationRecord.connection_pool.active_connection&.transaction_open?).to be(true)
          read_page
          expect(response.parsed_body.pluck(:id)).to eq([follow.tag.id.to_s])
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

      leases = []
      allow(Qsql).to receive(:with).and_wrap_original do |checkout, *args, **kwargs, &block|
        checkout.call(*args, **kwargs) do |db|
          result = nil
          labels = page_queries { result = block.call(db) }
          leases << labels if labels.any?
          result
        end
      end
      read_page
      expect(leases).to eq([%w(TagFollows::Queries::Page TagFollows::Queries::TagIdsForTags NativeFeaturedTagQueries::TagIdsForTags)])
      expect(response.parsed_body).to match([
        a_hash_including('name' => 'MiXeD', 'id' => mixed.id.to_s, 'following' => true, 'featuring' => true),
        a_hash_including('name' => 'plain', 'id' => plain.id.to_s, 'following' => true, 'featuring' => false),
      ])
      expect(response).to include_pagination_headers(prev: api_v1_followed_tags_url(since_id: latest.id))
    end

    it 'uses only the page query after auth for an empty account', :aggregate_failures do
      create_tag_follow(account: Fabricate(:account))
      ApplicationRecord.connection_pool.release_connection
      expect(page_queries { read_page }).to eq(%w(TagFollows::Queries::Page))
      expect(response.body).to eq('[]')
      expect(response.headers['Link']).to be_nil
    end

    it 'applies both bounds to forward pages and accepts query bearer and cookie requests', :aggregate_failures do
      low = create_tag_follow(account: user.account)
      middle = create_tag_follow(account: user.account)
      high = create_tag_follow(account: user.account)
      ApplicationRecord.connection_pool.release_connection

      read_page "#{path}?limit=1&min_id=#{low.id}&max_id=#{high.id}&since_id=#{high.id}"
      expect(response).to include_pagination_headers(
        prev: api_v1_followed_tags_url(limit: 1, since_id: middle.id),
        next: api_v1_followed_tags_url(limit: 1, max_id: middle.id)
      )
      expect(response.parsed_body.pluck(:id)).to eq([middle.tag.id.to_s])
      read_page "#{path}?max_id[]=1&since_id=&min_id=abc"
      expect(response.parsed_body).to eq([])
      result = read_page
      expect(read_page("#{path}?access_token=#{token.token}", request_headers: {})).to eq(result)
      expect(read_page(request_headers: headers.merge('Cookie' => 'followed-tags-probe=present'))).to eq(result)
    end

    it 'does not infer a relationship from a stale page' do
      follow = create_tag_follow(account: user.account)
      allow(TagFollows).to receive(:page_for).and_wrap_original do |query, *args, **options|
        query.call(*args, **options).tap { TagFollows.delete_for(user.account, follow.tag) }
      end
      read_page
      expect(response.parsed_body).to match([a_hash_including('id' => follow.tag.id.to_s, 'following' => false)])
    end

    it 'reads through the current source when writes are prevented' do
      follow = create_tag_follow(account: user.account)
      ClimateControl.modify REPLICA_DB_NAME: 'followed-tags-probe' do
        ActiveRecord::Base.connected_to(role: :writing, prevent_writes: true) do
          read_page
          expect(response.parsed_body.pluck(:id)).to eq([follow.tag.id.to_s])
        end
      end
    end

    it 'rejects a revoked token before loading any tags', :aggregate_failures do
      read_page
      expect(response).to have_http_status(:ok)
      token.update_column(:revoked_at, Time.current)
      expect(page_queries { read_page }).to be_empty
      expect(response).to have_http_status(:unauthorized)
      expect(response.headers['Link']).to be_nil
    end

    it 'preserves the scope and owner gates without reading a page', :aggregate_failures do
      token.update!(scopes: 'write:follows')
      ApplicationRecord.connection_pool.release_connection
      expect(page_queries { read_page }).to be_empty
      expect(response).to have_http_status(:forbidden)

      token.update!(resource_owner_id: nil, scopes: 'read:follows')
      ApplicationRecord.connection_pool.release_connection
      expect(page_queries { read_page }).to be_empty
      expect(response).to have_http_status(:unprocessable_content)
    end

    it 'preserves an overdue token tracking write and leaves a recent token unchanged', :aggregate_failures do
      travel_to(Time.zone.at(1_800_000_000)) do
        token.update!(last_used_at: 25.hours.ago, last_used_ip: '192.0.2.1')
        user.update!(current_sign_in_at: Time.current)
        ApplicationRecord.connection_pool.release_connection
        request_headers = headers.merge('REMOTE_ADDR' => '2001:db8::21')

        read_page(request_headers:)
        expect(response).to have_http_status(:ok)
        expect(token.reload.last_used_at).to eq(Time.current)
        expect(token.last_used_ip.to_s).to eq('2001:db8::21')
        ApplicationRecord.connection_pool.release_connection
      end

      travel_to(Time.zone.at(1_800_000_060)) do
        read_page(request_headers: headers.merge('REMOTE_ADDR' => '192.0.2.2'))
        expect(token.reload.last_used_at).to eq(1.minute.ago)
        expect(token.last_used_ip.to_s).to eq('2001:db8::21')
      end
    end
  end
end
