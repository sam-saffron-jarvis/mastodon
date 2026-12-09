# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Standalone bookmark creation', :clean_committed_records, use_transactional_tests: false do
  let(:user) { Fabricate(:user, current_sign_in_at: Time.current) }
  let(:application) { Fabricate(:application) }
  let(:token) { Fabricate(:accessible_access_token, application:, resource_owner_id: user.id, scopes: 'write:bookmarks', last_used_at: Time.current) }
  let(:status) { Fabricate(:status, account: user.account, text: 'Plain & filtered') }
  let(:path) { "/api/v1/statuses/#{status.id}/bookmark" }

  around do |example|
    pools = HomeTimelineDatabase.instance_variable_get(:@pools)
    writer_config = HomeTimelineDatabase.instance_variable_get(:@writer_config)
    config = ApplicationRecord.connection_pool.db_config
    pool = HomeTimelineDatabase.send(:build_pool, config, Rails.application.config.qsql)
    HomeTimelineDatabase.instance_variable_set(:@writer_config, config)
    HomeTimelineDatabase.instance_variable_set(:@pools, { writing: pool, reading: pool }.freeze)
    ClimateControl.modify(QSQL_WRITE_EXPERIMENT: nil) { example.run }
  ensure
    HomeTimelineDatabase.instance_variable_set(:@pools, pools)
    HomeTimelineDatabase.instance_variable_set(:@writer_config, writer_config)
    pool&.disconnect!
  end

  before do
    UserRole.everyone
    path
  end

  it 'uses the standalone writer by default and does not insert again on duplicate', :aggregate_failures do
    expect(HomeTimelineDatabase).to receive(:with_bookmark_creation_writer).twice.and_call_original
    expect(BookmarkQueries::Insert).to receive(:call).once.and_call_original

    request_bookmark

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: status.id.to_s, content: '<p>Plain &amp; filtered</p>', bookmarked: true)
    body = response.body
    original = BookmarkRepository.find(account_id: user.account.id, status_id: status.id)

    request_bookmark

    expect(response).to have_http_status(:ok)
    expect(response.body).to eq(body)
    expect(BookmarkRepository.find(account_id: user.account.id, status_id: status.id)).to have_attributes(id: original.id, updated_at: original.updated_at)
    expect(BookmarkRepository.count_for_account(user.account.id)).to eq(1)
  end

  it 'uses one typed token read for an unknown bearer and preserves the stock challenge', :aggregate_failures do
    credential = 'unknown-bookmark-credential'
    expect(BookmarkRepository).not_to receive(:create_or_find!)
    stock = stock_response { request_bookmark(credential:) }
    expect(stock.first).to eq(401)

    reads = token_reads { request_bookmark(credential:) }

    expect(response_signature).to eq(stock)
    expect(reads).to eq(%w(NativeApiAuthQueries::RequestToken))
  end

  it 'uses one typed token read for an ownerless bearer and preserves the stock 422', :aggregate_failures do
    client = Fabricate(:client_credentials_token, application:, scopes: 'write:bookmarks', last_used_at: Time.current)
    expect(NativeApiAuthQueries::StatusCreateOwner).not_to receive(:call)
    expect(BookmarkRepository).not_to receive(:create_or_find!)
    stock = stock_response { request_bookmark(credential: client.token) }
    expect(stock.first).to eq(422)

    reads = token_reads { request_bookmark(credential: client.token) }

    expect(response_signature).to eq(stock)
    expect(reads).to eq(%w(NativeApiAuthQueries::RequestToken))
  end

  it 'returns the stock 404 for a missing status without repeating the status lookup', :aggregate_failures do
    url = '/api/v1/statuses/9223372036854775807/bookmark'
    expect(BookmarkRepository).not_to receive(:create_or_find!)
    stock = stock_response { request_bookmark(url:) }
    expect(stock.first).to eq(404)
    expect(Status).not_to receive(:find)

    reads = policy_reads { request_bookmark(url:) }

    expect(response_signature).to eq(stock)
    expect(reads).to eq(%w(NativeBookmarkCreationQueries::Root))
  end

  it 'uses the stock writer for an authorized private status selected by the root read', :aggregate_failures do
    private_status = Fabricate(:status, account: user.account, visibility: :private)
    expect(HomeTimelineDatabase).not_to receive(:with_bookmark_creation_writer)
    expect(Status).not_to receive(:find)

    reads = policy_reads { request_bookmark(url: "/api/v1/statuses/#{private_status.id}/bookmark") }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: private_status.id.to_s, bookmarked: true)
    expect(reads).to eq(%w(NativeBookmarkCreationQueries::Root))
    expect(BookmarkRepository.find(account_id: user.account.id, status_id: private_status.id)).to be_present
  end

  context 'when visibility changes during the request' do
    let(:author) { Fabricate(:account) }
    let(:status) { Fabricate(:status, account: author) }

    it 'treats a discarded status as missing even if it is restored after the status read', :aggregate_failures do
      status.update_column(:deleted_at, Time.current)
      id = status.id
      restore = -> { Status.unscoped.where(id:).update_all(deleted_at: nil) }
      expect(NativeBookmarkCreationQueries::Root).to receive(:call).once.and_wrap_original do |read, db, **binds|
        read.call(db, **binds).tap { commit_change(&restore) }
      end
      expect(Status).not_to receive(:find)
      expect(BookmarkRepository).not_to receive(:create_or_find!)

      reads = policy_reads { request_bookmark }

      expect(response).to have_http_status(:not_found)
      expect(reads).to eq(%w(NativeBookmarkCreationQueries::Root))
      expect(Status.exists?(id)).to be(true)
    end

    it 'does not reopen a private status made public after the status read', :aggregate_failures do
      status.update_column(:visibility, :private)
      id = status.id
      publish = -> { Status.where(id:).update_all(visibility: :public) }
      expect(Status).to receive(:find).with(id.to_s).once.and_wrap_original do |find, raw_id|
        find.call(raw_id).tap { commit_change(&publish) }
      end
      expect(NativeBookmarkCreationQueries::Root).to receive(:call).once.and_wrap_original do |read, db, **binds|
        read.call(db, **binds).tap { commit_change(&publish) }
      end
      expect(BookmarkRepository).not_to receive(:create_or_find!)

      stock = stock_response { request_bookmark }
      expect(stock.first).to eq(404)
      expect(status.reload).to be_public_visibility
      status.update_column(:visibility, :private)

      reads = policy_reads { request_bookmark }

      expect(response_signature).to eq(stock)
      expect(reads).to eq(%w(NativeBookmarkCreationQueries::Root))
      expect(status.reload).to be_public_visibility
    end

    it 'observes an author suspension committed after the status read, before any block read', :aggregate_failures do
      author_id = author.id
      suspended_at = Time.current
      suspend = -> { Account.where(id: author_id).update_all(suspended_at:) }
      allow(Status).to receive(:find).with(status.id.to_s).and_wrap_original do |find, id|
        find.call(id).tap { commit_change(&suspend) }
      end
      expect(NativeBookmarkCreationQueries::Root).to receive(:call).once.and_wrap_original do |read, db, **binds|
        read.call(db, **binds).tap { commit_change(&suspend) }
      end
      expect(BookmarkRepository).not_to receive(:create_or_find!)

      stock = stock_response { request_bookmark }
      expect(stock.first).to eq(404)
      expect(author.reload).to be_suspended
      author.update_column(:suspended_at, nil)

      reads = policy_reads { request_bookmark }

      expect(response_signature).to eq(stock)
      expect(reads).to eq(%w(NativeBookmarkCreationQueries::Root NativeBookmarkCreationQueries::ShowAuthor))
      expect(BookmarkRepository.count_for_account(user.account.id)).to eq(0)
    end

    it 'observes an author block committed after the author read, before Doorkeeper scope denial', :aggregate_failures do
      token.update!(scopes: 'read')
      link = { account_id: author.id, target_account_id: user.account.id }
      block = -> { Block.insert!(link) }
      allow(Status).to receive(:find).with(status.id.to_s).and_wrap_original do |find, id|
        find.call(id).tap do |record|
          allow(record.association(:account)).to receive(:load_target).and_wrap_original do |load|
            load.call.tap { commit_change(&block) }
          end
        end
      end
      expect(NativeBookmarkCreationQueries::ShowAuthor).to receive(:call).once.and_wrap_original do |read, db, **binds|
        read.call(db, **binds).tap { commit_change(&block) }
      end
      expect(BookmarkRepository).not_to receive(:create_or_find!)

      stock = stock_response { request_bookmark }
      expect(stock.first).to eq(404)
      expect(Block.where(link).delete_all).to eq(1)

      reads = policy_reads { request_bookmark }

      expect(response_signature).to eq(stock)
      expect(reads).to eq(%w(NativeBookmarkCreationQueries::Root NativeBookmarkCreationQueries::ShowAuthor NativeBookmarkCreationQueries::ShowBlocked))
      expect(BookmarkRepository.count_for_account(user.account.id)).to eq(0)
    end
  end

  def request_bookmark(credential: token.token, url: path)
    ApplicationRecord.connection_pool.release_connection
    post url, headers: { 'Authorization' => "Bearer #{credential}" }
  end

  def stock_response
    # Use the identical request and leave Doorkeeper to do its ordinary lookup.
    # The default path in the subsequent request does not stub the snapshot.
    allow(NativeApiAuth).to receive(:capture_request_token).and_return(nil)
    yield
    response_signature
  ensure
    allow(NativeApiAuth).to receive(:capture_request_token).and_call_original
  end

  def response_signature
    [response.status, response.body, response.headers['WWW-Authenticate']]
  end

  def commit_change(&mutation)
    # A separate connection commits before the next read without clearing the
    # request thread's query cache, as in the bearer snapshot parity spec.
    Thread.new do
      ApplicationRecord.with_connection(prevent_permanent_checkout: true) { mutation.call }
    end.value
  end

  def policy_reads(&block)
    capture_notifications('sql.qsql', &block).filter_map { |event| event.payload[:label] }.grep(/\ANativeBookmarkCreationQueries::/)
  end

  def token_reads(&block)
    capture_notifications(/\Asql\.(?:active_record|qsql)\z/, &block).filter_map do |event|
      next unless event.payload[:sql]&.match?(/\bSELECT\b.*\bFROM "?oauth_access_tokens"?\s/m)

      event.payload[:label] || event.name
    end
  end
end
