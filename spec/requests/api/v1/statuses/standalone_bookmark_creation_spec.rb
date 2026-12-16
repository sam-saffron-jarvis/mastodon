# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Bookmark creation at transaction and policy boundaries', :clean_committed_records, use_transactional_tests: false do
  let(:user) { Fabricate(:user, current_sign_in_at: Time.current) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'write:bookmarks', last_used_at: Time.current) }
  let(:author) { Fabricate(:account) }
  let(:status) { Fabricate(:status, account: author, text: 'Plain & filtered') }
  let(:path) { "/api/v1/statuses/#{status.id}/bookmark" }

  it 'returns the same bookmarked status and timestamp on a repeated request', :aggregate_failures do
    expect(Bookmarks::Queries::Insert).to receive(:call).once.and_call_original
    request_bookmark
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: status.id.to_s, content: '<p>Plain &amp; filtered</p>', bookmarked: true)
    body = response.body
    original = persisted_bookmark

    request_bookmark
    expect(response).to have_http_status(:ok)
    expect(response.body).to eq(body)
    expect(persisted_bookmark).to have_attributes(id: original.id, updated_at: original.updated_at)
    expect(BookmarkRepository.count_for_account(user.account.id)).to eq(1)
  end

  it 'returns the independently committed pair winner without replaying the insert', :aggregate_failures do
    path
    winner_id = nil
    expect(Bookmarks::Queries::Insert).to receive(:call).once.and_wrap_original do |insert, db, **binds|
      winner_id = commit_independently do
        Qsql.source.with(connection_owner: ApplicationRecord) { |other_db| insert.call(other_db, **binds).id }
      end
      insert.call(db, **binds)
    end
    expect(Bookmarks::Queries::Find).to receive(:call).twice.and_call_original

    request_bookmark

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(bookmarked: true)
    expect(BookmarkRepository.count_for_account(user.account.id)).to eq(1)
    expect(BookmarkRepository.find_entry(winner_id)).to have_attributes(account_id: user.account_id, status_id: status.id)
  end

  it 'does not search for a pair winner or reinsert after a uniqueness rejection at commit', :aggregate_failures do
    path
    expect(Bookmarks::Queries::Find).to receive(:call).once.and_call_original
    intercept_commit_after_insert do |_commit, connection|
      connection.raw_connection.exec('DO $$ BEGIN RAISE unique_violation; END $$')
    rescue PG::UniqueViolation => e
      raise Mastodon::Persistence::RecordNotUnique, e.message
    end

    request_bookmark

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body).to include(error: 'Duplicate record')
    expect(BookmarkRepository.count_for_account(user.account.id)).to eq(0)
  end

  it 'does not repeat an inserted bookmark after losing the COMMIT acknowledgement', :aggregate_failures do
    path
    expect(Bookmarks::Queries::Find).to receive(:call).once.and_call_original
    intercept_commit_after_insert do |commit, _connection|
      commit.call
      raise Mastodon::Persistence::ConnectionFailed, 'lost bookmark COMMIT acknowledgement'
    end

    expect { request_bookmark }.to raise_error(Mastodon::Persistence::ConnectionFailed, /lost bookmark COMMIT/)
    expect(BookmarkRepository.count_for_account(user.account.id)).to eq(1)
  end

  it 'rolls back a created bookmark when the outer transaction aborts' do
    Account.transaction do
      request_bookmark
      expect(response).to have_http_status(:ok)
      expect(persisted_bookmark).to be_present
      raise ActiveRecord::Rollback
    end

    expect(persisted_bookmark).to be_nil
  end

  it 'returns a bearer challenge for an invalid credential and rejects an ownerless client without writing', :aggregate_failures do
    expect(BookmarkRepository).not_to receive(:create_or_find!)
    request_bookmark(credential: 'unknown-bookmark-credential')
    expect(response).to have_http_status(:unauthorized)
    expect(response.headers['WWW-Authenticate']).to start_with('Bearer')

    client = Fabricate(:client_credentials_token, scopes: 'write:bookmarks')
    request_bookmark(credential: client.token)
    expect(response).to have_http_status(:unprocessable_content)
  end

  it 'returns not found for a missing status without trying to create an entry' do
    expect(BookmarkRepository).not_to receive(:create_or_find!)
    request_bookmark(url: '/api/v1/statuses/9223372036854775807/bookmark')
    expect(response).to have_http_status(:not_found)
  end

  it 'still allows a private status from a followed author', :aggregate_failures do
    StatusFixture.write_row(status, visibility: :private)
    user.account.follow!(author)

    request_bookmark

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: status.id.to_s, bookmarked: true)
    expect(persisted_bookmark).to be_present
  end

  it 'treats a discarded status as absent even if restored immediately after the status read', :aggregate_failures do
    StatusFixture.write_row(status, deleted_at: Time.current)
    path
    expect(StatusGraphQueries::FindStatus).to receive(:call).once.and_wrap_original do |read, db, **binds|
      read.call(db, **binds).tap { commit_independently { StatusFixture.write_row(status, deleted_at: nil) } }
    end
    expect(BookmarkRepository).not_to receive(:create_or_find!)

    request_bookmark

    expect(response).to have_http_status(:not_found)
    expect(status.reload).not_to be_discarded
  end

  it 'does not reopen a private status made public after the status read', :aggregate_failures do
    StatusFixture.write_row(status, visibility: :private)
    after_reading_status { StatusFixture.write_row(status, visibility: :public) }
    expect(BookmarkRepository).not_to receive(:create_or_find!)

    request_bookmark

    expect(response).to have_http_status(:not_found)
    expect(status.reload).to be_public_visibility
  end

  it 'observes an author suspension committed after reading the status', :aggregate_failures do
    after_reading_status { author.update_column(:suspended_at, Time.current) }
    expect(BookmarkRepository).not_to receive(:create_or_find!)

    request_bookmark

    expect(response).to have_http_status(:not_found)
    expect(author.reload).to be_suspended
  end

  it 'observes a block committed after the author read, before the scope check', :aggregate_failures do
    token.update!(scopes: 'read')
    path
    author_id = author.id
    pending = true
    allow(AccountQueries::Find).to receive(:call).and_wrap_original do |read, db, id:|
      read.call(db, id:).tap do
        if pending && id == author_id
          pending = false
          commit_independently { author.block!(user.account) }
        end
      end
    end
    expect(BookmarkRepository).not_to receive(:create_or_find!)

    request_bookmark

    expect(response).to have_http_status(:not_found)
    expect(author.blocking?(user.account)).to be true
  end

  private

  def request_bookmark(credential: token.token, url: path)
    post url, headers: { 'Authorization' => "Bearer #{credential}" }
  end

  def persisted_bookmark
    BookmarkRepository.find(account_id: user.account_id, status_id: status.id)
  end

  def commit_independently(&block)
    on_separate_database_connection(ApplicationRecord, &block)
  end

  def after_reading_status(&mutation)
    path
    expect(Status).to receive(:find).with(status.id.to_s).once.and_wrap_original do |read, id|
      read.call(id).tap { commit_independently(&mutation) }
    end
  end

  def intercept_commit_after_insert(&fault)
    expect(Bookmarks::Queries::Insert).to receive(:call).once.and_wrap_original do |insert, db, **binds|
      insert.call(db, **binds).tap do
        connection = ApplicationRecord.connection_pool.active_connection
        pending = true
        allow(connection).to receive(:commit_db_transaction).and_wrap_original do |commit|
          next commit.call unless pending

          pending = false
          fault.call(commit, connection)
        end
      end
    end
  end
end
