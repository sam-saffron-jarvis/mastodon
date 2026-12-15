# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Tag follows' do
  include_context 'with API authentication', oauth_scopes: 'write:follows'

  let(:tag) { Fabricate(:tag, name: 'gardening', display_name: 'Gardening') }
  let(:limiter) { RateLimiter.new(user.account, family: :follows) }

  def remaining
    limiter.to_headers.fetch('X-RateLimit-Remaining').to_i
  end

  def sequence_value
    ActiveRecord::Base.connection.select_value("SELECT pg_sequence_last_value(pg_get_serial_sequence('tag_follows', 'id'))").to_i
  end

  def follow_count(account = user.account, target = tag)
    ActiveRecord::Base.connection.select_value(
      "SELECT count(*) FROM tag_follows WHERE account_id = #{account.id} AND tag_id = #{target.id}"
    ).to_i
  end

  describe 'POST /api/v1/tags/:id/follow' do
    it 'inserts the follow, records the follows rate limit and reports following' do
      before_sequence = sequence_value
      before_remaining = remaining

      post "/api/v1/tags/#{tag.name.upcase}/follow", headers: headers

      expect(response).to have_http_status(200)
      expect(response.parsed_body).to include(id: tag.id.to_s, name: 'Gardening', following: true)
      expect(follow_count).to eq(1)
      expect(sequence_value).to eq(before_sequence + 1)
      expect(remaining).to eq(before_remaining - 1)
    end

    it 'creates a missing tag through the follow' do
      post '/api/v1/tags/NewHashtag/follow', headers: headers

      expect(response).to have_http_status(200)
      new_tag = Tag.find_normalized!('newhashtag')
      expect(new_tag.display_name).to eq('NewHashtag')
      expect(follow_count(user.account, new_tag)).to eq(1)
    end

    it 'is idempotent: no insert, no sequence movement, no quota use' do
      create_tag_follow(account: user.account, tag:)
      RateLimiter::FAMILIES[:follows][:limit].times { limiter.record! }
      before_sequence = sequence_value

      post "/api/v1/tags/#{tag.name}/follow", headers: headers

      expect(response).to have_http_status(200)
      expect(response.parsed_body).to include(following: true)
      expect(response.headers['X-RateLimit-Remaining']).to eq('0')
      expect(follow_count).to eq(1)
      expect(sequence_value).to eq(before_sequence)
    end

    it 'does not leave a brand-new tag behind when the limiter rejects the follow' do
      RateLimiter::FAMILIES[:follows][:limit].times { limiter.record! }

      post '/api/v1/tags/BrandNew/follow', headers: headers

      expect(response).to have_http_status(429)
      expect(Tag.find_normalized('brandnew')).to be_nil
    end

    it 'rolls back the insert when the follows limiter rejects a fresh follow' do
      RateLimiter::FAMILIES[:follows][:limit].times { limiter.record! }
      before_sequence = sequence_value

      post "/api/v1/tags/#{tag.name}/follow", headers: headers

      expect(response).to have_http_status(429)
      expect(response.parsed_body).to eq({ 'error' => 'Too many requests' })
      expect(response.headers['X-RateLimit-Remaining']).to eq('0')
      expect(follow_count).to eq(0)
      # The insert ran and rolled back, so the sequence still advanced like stock.
      expect(sequence_value).to eq(before_sequence + 1)
    end
  end

  describe 'POST /api/v1/tags/:id/unfollow' do
    it 'removes only the caller’s follow and enqueues the unmerge worker' do
      create_tag_follow(account: user.account, tag:)
      other = Fabricate(:user).account
      create_tag_follow(account: other, tag:)

      post "/api/v1/tags/#{tag.name}/unfollow", headers: headers

      expect(response).to have_http_status(200)
      expect(response.parsed_body).to include(following: false)
      expect(follow_count).to eq(0)
      expect(follow_count(other)).to eq(1)
      expect(TagUnmergeWorker.jobs.pluck('args')).to eq([[tag.id, user.account.id]])
    end

    it 'keeps working, and keeps enqueueing, when there is nothing to delete' do
      2.times do |index|
        post "/api/v1/tags/#{tag.name}/unfollow", headers: headers

        expect(response).to have_http_status(200)
        expect(response.parsed_body).to include(following: false)
        expect(TagUnmergeWorker.jobs.count { |job| job['args'] == [tag.id, user.account.id] }).to eq(index + 1)
      end
    end
  end

  describe 'GET /api/v1/followed_tags' do
    let(:read_headers) do
      { 'Authorization' => "Bearer #{Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'read:follows').token}" }
    end
    let!(:follows) { Array.new(3) { create_tag_follow(account: user.account) } }

    def names
      response.parsed_body.pluck('name')
    end

    it 'returns this account’s followed tags newest first with relationships' do
      get '/api/v1/followed_tags', headers: read_headers

      expect(response).to have_http_status(200)
      expect(response.parsed_body.pluck('following')).to all(be(true))
      expect(names).to eq(follows.map { |follow| follow.tag.name }.reverse)
    end

    it 'emits stock pagination links from the follow ids' do
      get '/api/v1/followed_tags?limit=1', headers: read_headers

      expect(response.parsed_body.size).to eq(1)
      expect(response).to include_pagination_headers(
        prev: api_v1_followed_tags_url(limit: 1, since_id: follows.last.id),
        next: api_v1_followed_tags_url(limit: 1, max_id: follows.last.id)
      )
    end

    it 'follows max_id, since_id and min_id cursor semantics' do
      newest, middle, oldest = follows.map(&:id).reverse

      get "/api/v1/followed_tags?max_id=#{newest}", headers: read_headers
      expect(names).to eq(follows.first(2).map { |f| f.tag.name }.reverse)

      get "/api/v1/followed_tags?since_id=#{oldest}", headers: read_headers
      expect(names).to eq(follows.last(2).map { |f| f.tag.name }.reverse)

      get "/api/v1/followed_tags?min_id=#{oldest}", headers: read_headers
      expect(names).to eq(follows.last(2).map { |f| f.tag.name }.reverse)

      get "/api/v1/followed_tags?min_id=#{oldest}&max_id=#{newest}&since_id=#{newest}", headers: read_headers
      expect(names).to eq([middle].map { |id| follows.find { |f| f.id == id }.tag.name })
    end

    it 'treats blank and non-scalar cursors as absent and casts garbage like the bigint column' do
      get '/api/v1/followed_tags?max_id=&since_id=&min_id=', headers: read_headers
      expect(response.parsed_body.size).to eq(3)

      get '/api/v1/followed_tags?max_id[]=123', headers: read_headers
      expect(response.parsed_body.size).to eq(3)

      get '/api/v1/followed_tags?max_id=abc', headers: read_headers
      expect(response.parsed_body).to eq([])

      get '/api/v1/followed_tags?max_id=0', headers: read_headers
      expect(response.parsed_body).to eq([])
    end

    %w(since_id min_id).each do |cursor|
      it "returns an empty page without links for a malformed #{cursor}" do
        get "/api/v1/followed_tags?#{cursor}=abc&limit=1", headers: read_headers

        expect(response).to have_http_status(200)
        expect(response.body).to eq('[]')
        expect(response.headers['Link']).to be_nil
      end

      it "returns an empty page for a malformed #{cursor} with a valid upper bound" do
        get "/api/v1/followed_tags?#{cursor}=-x&max_id=#{follows.last.id}", headers: read_headers

        expect(response.parsed_body).to eq([])
      end
    end

    it 'accepts numeric prefixes for both bounds and ignores malformed since_id when min_id is present' do
      oldest, middle, newest = follows.map(&:id)

      get '/api/v1/followed_tags', headers: read_headers, params: { min_id: "#{oldest}tail", max_id: "#{newest}tail", since_id: 'abc', limit: 1 }

      expect(names).to eq([follows[1].tag.name])
      expect(response).to include_pagination_headers(
        prev: api_v1_followed_tags_url(limit: 1, since_id: middle),
        next: api_v1_followed_tags_url(limit: 1, max_id: middle)
      )
    end

    it 'uses the numeric prefixes of since_id and max_id when min_id is blank' do
      oldest, _, newest = follows.map(&:id)

      get '/api/v1/followed_tags', headers: read_headers, params: { min_id: ' ', since_id: "#{oldest}tail", max_id: "#{newest}tail" }

      expect(names).to eq([follows[1].tag.name])
    end

    it 'does not fall back to since_id when min_id is malformed' do
      get '/api/v1/followed_tags', headers: read_headers, params: { min_id: 'abc', since_id: follows.first.id }

      expect(response.parsed_body).to eq([])
    end

    def get_json_body(payload)
      body = payload.to_json
      get '/api/v1/followed_tags', headers: read_headers.merge('Content-Type' => 'application/json'),
                                   env: { 'rack.input' => StringIO.new(body), 'CONTENT_LENGTH' => body.bytesize.to_s }
    end

    it 'uses a fractional since_id from a JSON body like the bigint column' do
      get_json_body(since_id: follows.first.id + 0.5)

      expect(names).to eq(follows.drop(1).reverse.map { |follow| follow.tag.name })
    end

    it 'serializes true and omits false from a JSON body like stock' do
      get_json_body(max_id: true)
      expect(response.parsed_body).to eq([])
      expect(response.headers['Link']).to be_nil

      get_json_body(max_id: false)
      expect(names).to eq(follows.reverse.map { |follow| follow.tag.name })
    end

    it 'raises for an out-of-range numeric JSON cursor' do
      expect { get_json_body(min_id: 1e30) }.to raise_error(ActiveModel::RangeError)
    end

    it 'raises for an out-of-range bigint only when that cursor is used' do
      oversized = 2**63
      expect { get "/api/v1/followed_tags?since_id=#{oversized}", headers: read_headers }
        .to raise_error(ActiveModel::RangeError)

      get "/api/v1/followed_tags?min_id=#{follows.first.id}&since_id=#{oversized}", headers: read_headers
      expect(names).to eq(follows.drop(1).reverse.map { |follow| follow.tag.name })
    end

    it 'returns an empty page without links for an account with no follows' do
      empty = Fabricate(:user)
      token = Fabricate(:accessible_access_token, resource_owner_id: empty.id, scopes: 'read:follows')

      get '/api/v1/followed_tags', headers: { 'Authorization' => "Bearer #{token.token}" }

      expect(response.parsed_body).to eq([])
      expect(response.headers['Link']).to be_nil
    end
  end

  describe 'hashtag fan-out' do
    it 'queues one tags job per recently signed-in follower of each tagged hashtag' do
      active = Fabricate(:user)
      inactive = Fabricate(:user)
      inactive.update!(current_sign_in_at: 30.days.ago)
      irrelevant = Fabricate(:user)
      [active, inactive].each { |u| create_tag_follow(account: u.account, tag:) }
      create_tag_follow(account: irrelevant.account, tag: Fabricate(:tag))

      status = Fabricate(:status, visibility: :public)
      status.add_tag(tag)

      expect { FanOutOnWriteService.new.call(status) }
        .to change { FeedInsertWorker.jobs.size }.by(1)
      expect(FeedInsertWorker.jobs.last['args']).to eq([status.id, active.account.id, 'tags', { 'update' => nil }])
    end
  end
end
