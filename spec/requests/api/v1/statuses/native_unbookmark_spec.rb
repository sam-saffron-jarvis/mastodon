# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Unbookmark transaction and visibility boundaries' do
  let(:user) { Fabricate(:user) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'write:bookmarks', last_used_at: Time.current) }
  let(:status) { Fabricate(:status) }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

  it 'allows an owned bookmark to be removed even when the underlying status is now hidden', :aggregate_failures do
    bookmark = Fabricate(:bookmark, account: user.account, status: status)
    other = Fabricate(:bookmark, status: status)
    status.account.block!(user.account)
    expect(Bookmarks::Queries::Delete).to receive(:call).with(anything, id: bookmark.id).once.and_call_original

    unbookmark
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: status.id.to_s, bookmarked: false)
    expect(BookmarkRepository.find_entry(bookmark.id)).to be_nil
    expect(BookmarkRepository.find_entry(other.id)).to be_present

    unbookmark
    expect(response).to have_http_status(:not_found)
  end

  it 'rewinds the self-unbookmark cleanup cursor after a successful delete', :aggregate_failures do
    own_status = Fabricate(:status, account: user.account)
    bookmark = Fabricate(:bookmark, account: user.account, status: own_status)
    policy = Fabricate(:account_statuses_cleanup_policy, account: user.account)
    policy.record_last_inspected(own_status.id + 1)

    unbookmark(own_status)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(bookmarked: false)
    expect(BookmarkRepository.find_entry(bookmark.id)).to be_nil
    expect(policy.last_inspected).to eq(own_status.id)
  end

  it 'does not delete a bookmark for a discarded status', :aggregate_failures do
    bookmark = Fabricate(:bookmark, account: user.account, status: status)
    status.discard
    expect(Bookmarks::Queries::Delete).not_to receive(:call)

    unbookmark

    expect(response).to have_http_status(:not_found)
    expect(BookmarkRepository.find_entry(bookmark.id)).to be_present
  end

  it 'participates in an enclosing transaction and rolls the delete back' do
    bookmark = Fabricate(:bookmark, account: user.account, status: status)

    Account.transaction(requires_new: true) do
      unbookmark
      expect(response).to have_http_status(:ok)
      expect(BookmarkRepository.find_entry(bookmark.id)).to be_nil
      raise ActiveRecord::Rollback
    end

    expect(BookmarkRepository.find_entry(bookmark.id)).to be_present
  end

  it 'does not repeat a confirmed delete after losing the commit acknowledgement', :clean_committed_records, use_transactional_tests: false do
    bookmark = Fabricate(:bookmark, account: user.account, status: status)
    expect(Bookmarks::Queries::Delete).to receive(:call).with(anything, id: bookmark.id).once.and_wrap_original do |delete, db, **binds|
      delete.call(db, **binds).tap do
        connection = ApplicationRecord.connection_pool.active_connection
        pending = true
        allow(connection).to receive(:commit_db_transaction).and_wrap_original do |commit|
          commit.call.tap do
            next unless pending

            pending = false
            raise Mastodon::Persistence::ConnectionFailed, 'lost unbookmark COMMIT acknowledgement'
          end
        end
      end
    end

    expect { unbookmark }.to raise_error(Mastodon::Persistence::ConnectionFailed, /lost unbookmark COMMIT/)
    expect(BookmarkRepository.find_entry(bookmark.id)).to be_nil
  end

  it 'does not mutate another account’s bookmark or a wrong-scope request', :aggregate_failures do
    bookmark = Fabricate(:bookmark, account: user.account, status: status)
    other = Fabricate(:bookmark, status: status)
    token.update!(scopes: 'read')
    expect(Bookmarks::Queries::Delete).not_to receive(:call)

    unbookmark

    expect(response).to have_http_status(:forbidden)
    expect(BookmarkRepository.find_entry(bookmark.id)).to be_present
    expect(BookmarkRepository.find_entry(other.id)).to be_present
  end

  def unbookmark(target = status)
    post "/api/v1/statuses/#{target.id}/unbookmark", headers:
  end
end
