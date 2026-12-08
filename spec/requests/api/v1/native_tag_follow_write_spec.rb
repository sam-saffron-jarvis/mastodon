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
  let(:path) { "/api/v1/tags/#{tag.name.upcase}/follow" }
  let(:limiter) { RateLimiter.new(user.account, family: :follows) }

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

  def tag_follow_statements(path, request_headers)
    events = ClimateControl.modify(QSQL_WRITE_EXPERIMENT: '1') do
      capture_notifications(/\A(?:sql\.active_record|sql\.qsql|native\.write_spike)\z/) { post path, headers: request_headers }
    end
    expect(events.map(&:name).uniq).to eq(['sql.active_record'])

    statements = events.filter_map do |event|
      sql = event.payload[:sql]
      sql if !event.payload[:cached] && (sql&.include?('"tag_follows"') || event.payload[:name] == 'TRANSACTION')
    end
    # Ignore any auth/session transaction before the initial follow lookup.
    statements.drop_while { |sql| !sql.include?('"tag_follows"') }
  end

  def follow_sequence
    TagFollow.with_connection do |connection|
      connection.select_value("SELECT pg_sequence_last_value(pg_get_serial_sequence('tag_follows', 'id'))")
    end
  end

  it 'uses the stock insert and records the follows rate limit once', :aggregate_failures do
    stock = tag_follow_statements(path, headers)
    expect(response).to have_http_status(200)
    stock_body = response.body
    stock_header_remaining = response.headers['X-RateLimit-Remaining'].to_i
    TagFollow.find_by!(account: user.account, tag: tag).destroy!
    remaining = limiter.to_headers.fetch('X-RateLimit-Remaining').to_i

    expect(tag_follow_statements(path, write_headers)).to eq(stock)
    expect(stock.grep(/\AINSERT INTO "tag_follows"/).size).to eq(1)
    expect(response).to have_http_status(200)
    expect(response.body).to eq(stock_body)
    expect(response.parsed_body).to include(id: tag.id.to_s, name: 'Gardening', following: true)
    expect(TagFollow.where(account: user.account, tag: tag).count).to eq(1)
    expect(limiter.to_headers.fetch('X-RateLimit-Remaining').to_i).to eq(remaining - 1)
    expect(response.headers['X-RateLimit-Remaining'].to_i).to eq(stock_header_remaining - 1)
  end

  it 'adds no preflight and does not advance the sequence or consume quota on duplicate follows', :aggregate_failures do
    follow = Fabricate(:tag_follow, tag: tag, account: user.account)
    RateLimiter::FAMILIES[:follows][:limit].times { limiter.record! }
    sequence = follow_sequence
    stock = tag_follow_statements(path, headers)
    stock_body = response.body

    expect(tag_follow_statements(path, write_headers)).to eq(stock)
    expect(stock).to match([start_with('SELECT "tag_follows".*'), start_with('SELECT 1 AS one')])
    expect(response).to have_http_status(200)
    expect(response.body).to eq(stock_body)
    expect(response.parsed_body).to include(following: true)
    expect(response.headers['X-RateLimit-Remaining']).to eq('0')
    expect(limiter.to_headers['X-RateLimit-Remaining']).to eq('0')
    expect(TagFollow.where(account: user.account, tag: tag)).to contain_exactly(follow)
    expect(follow_sequence).to eq(sequence)
  end

  it 'uses the stock rollback when the follows limiter rejects a fresh follow', :aggregate_failures do
    RateLimiter::FAMILIES[:follows][:limit].times { limiter.record! }
    stock = tag_follow_statements(path, headers)
    expect(response).to have_http_status(429)
    stock_body = response.body
    sequence = follow_sequence

    expect(tag_follow_statements(path, write_headers)).to eq(stock)
    expect(stock.grep(/\AINSERT INTO "tag_follows"/).size).to eq(1)
    expect(stock).to include('ROLLBACK')
    expect(response).to have_http_status(429)
    expect(response.body).to eq(stock_body)
    expect(response.headers['X-RateLimit-Remaining']).to eq('0')
    expect(TagFollow.where(account: user.account, tag: tag)).to_not exist
    expect(follow_sequence).to eq(sequence + 1)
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

  it 'creates new tags through Rails with write opt-in', :aggregate_failures do
    tag_follow_statements('/api/v1/tags/NewHashtag/follow', write_headers)

    expect(response).to have_http_status(200)
    expect(TagFollow.where(account: user.account, tag: Tag.find_normalized!('newhashtag'))).to exist
  end
end
