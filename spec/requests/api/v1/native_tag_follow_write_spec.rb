# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native followed hashtag writes', use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:follows'

  around do |example|
    DatabaseCleaner.cleaning { example.run }
  ensure
    Rails.application.load_seed
    Setting.registrations_mode = 'open'
  end

  before { Setting.registrations_mode = 'open' }

  let(:write_headers) { headers.merge('X-Qsql-Write' => '1') }
  let(:tag) { Fabricate(:tag, name: 'gardening', display_name: 'Gardening') }

  def probe_tag_follow_write(&block)
    ClimateControl.modify(QSQL_WRITE_EXPERIMENT: '1') do
      capture_notifications(/\A(?:native\.write_spike|sql\.qsql)\z/, &block)
    end
  end

  def expect_tag_follow_write(events, endpoint, query)
    expect(events.select { |event| event.name == 'native.write_spike' }.map(&:payload))
      .to eq([{ endpoint: endpoint, path: :native, reason: :supported }])
    expect(events.map { |event| event.payload[:label] }).to include("NativeTagFollowWriteQueries::#{query}")
  end

  it 'follows an existing normalized tag and records the stock rate limit once', :aggregate_failures do
    path = "/api/v1/tags/#{tag.name.upcase}/follow"
    limiter = RateLimiter.new(user.account, family: :follows)
    before_remaining = limiter.to_headers.fetch('X-RateLimit-Remaining').to_i
    events = probe_tag_follow_write { post path, headers: write_headers }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: tag.id.to_s, name: 'Gardening', following: true)
    expect(TagFollow.where(account: user.account, tag: tag).count).to eq(1)
    expect(limiter.to_headers.fetch('X-RateLimit-Remaining').to_i).to eq(before_remaining - 1)
    expect_tag_follow_write(events, :tag_follow_create, 'InsertFollow')

    events = probe_tag_follow_write { post path, headers: write_headers }

    expect(response).to have_http_status(:ok)
    expect(limiter.to_headers.fetch('X-RateLimit-Remaining').to_i).to eq(before_remaining - 1)
    expect(events.map(&:payload)).to include(a_hash_including(endpoint: :tag_follow_create, path: :stock))
  end

  it 'rolls back the inserted follow when the stock follows limiter rejects it', :aggregate_failures do
    limiter = RateLimiter.new(user.account, family: :follows)
    RateLimiter::FAMILIES[:follows][:limit].times { limiter.record! }

    events = probe_tag_follow_write { post "/api/v1/tags/#{tag.name}/follow", headers: write_headers }

    expect(response).to have_http_status(429)
    expect(response.headers['X-RateLimit-Remaining']).to eq('0')
    expect(TagFollow.where(account: user.account, tag: tag)).to_not exist
    expect(events.map { |event| event.payload[:label] }).to include('NativeTagFollowWriteQueries::InsertFollow')
  end

  it 'unfollows only for the caller and enqueues the same unmerge job on repeat', :aggregate_failures do
    Fabricate(:tag_follow, tag: tag, account: user.account)
    other_follow = Fabricate(:tag_follow, tag: tag)

    2.times do |count|
      events = probe_tag_follow_write { post "/api/v1/tags/#{tag.name}/unfollow", headers: write_headers }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(id: tag.id.to_s, following: false)
      expect(TagFollow.where(tag: tag)).to contain_exactly(other_follow)
      expect(TagUnmergeWorker.jobs.count { |job| job['args'] == [tag.id, user.account.id] }).to eq(count + 1)
      expect_tag_follow_write(events, :tag_follow_delete, 'DeleteFollow')
    end
  end

  it 'creates new tags through Rails rather than probing tag autosave', :aggregate_failures do
    events = probe_tag_follow_write { post '/api/v1/tags/NewHashtag/follow', headers: write_headers }

    expect(response).to have_http_status(:ok)
    expect(TagFollow.where(account: user.account, tag: Tag.find_normalized!('newhashtag'))).to exist
    expect(events.map(&:payload)).to include(a_hash_including(endpoint: :tag_follow_create, path: :stock))
  end
end
