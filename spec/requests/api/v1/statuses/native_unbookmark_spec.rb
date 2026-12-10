# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native unbookmark', :clean_committed_records, use_transactional_tests: false do
  let(:user) { Fabricate(:user) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'write:bookmarks') }
  let(:status) { Fabricate(:status) }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

  around do |example|
    ClimateControl.modify(QSQL_UNBOOKMARK_EXPERIMENT: nil) { example.run }
  end

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    allow(Chewy).to receive(:enabled?).and_return(false)
    UserRole.everyone
  end

  it 'uses the direct writer once and does not authorize show on a stored hit', :aggregate_failures do
    bookmark = Fabricate(:bookmark, account: user.account, status: status)
    status.account.block!(user.account)
    expect(HomeTimelineDatabase).to receive(:with_unbookmark_writer).once.and_call_original
    expect(BookmarkQueries::Delete).to receive(:call).with(anything, id: bookmark.id).once.and_call_original

    unbookmark

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: status.id.to_s, bookmarked: false)
    expect(BookmarkRepository.find_entry(bookmark.id)).to be_nil

    unbookmark

    expect(response).to have_http_status(:not_found)
  end

  it 'keeps the self-unbookmark cleanup callback on the stock writer', :aggregate_failures do
    own_status = Fabricate(:status, account: user.account)
    bookmark = Fabricate(:bookmark, account: user.account, status: own_status)
    policy = Fabricate(:account_statuses_cleanup_policy, account: user.account)
    policy.record_last_inspected(own_status.id + 1)
    expect(HomeTimelineDatabase).not_to receive(:with_unbookmark_writer)

    unbookmark(own_status)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(bookmarked: false)
    expect(BookmarkRepository.find_entry(bookmark.id)).to be_nil
    expect(policy.reload.last_inspected).to eq(own_status.id)
  end

  it 'uses the Rails transaction when a connection is leased after the typed status read', :aggregate_failures do
    bookmark = Fabricate(:bookmark, account: user.account, status: status)
    expect(NativeUnbookmarkReads).to receive(:preload_status).and_wrap_original do |preload, entry|
      preload.call(entry).tap do
        ApplicationRecord.lease_connection
      end
    end
    expect(HomeTimelineDatabase).not_to receive(:with_unbookmark_writer)
    expect(BookmarkQueries::Delete).to receive(:call).with(anything, id: bookmark.id).once.and_call_original

    unbookmark

    expect(response).to have_http_status(:ok)
    expect(BookmarkRepository.find_entry(bookmark.id)).to be_nil
  ensure
    ApplicationRecord.connection_pool.release_connection
  end

  it 'does not retry an unbookmark after losing the commit acknowledgement', :aggregate_failures do
    bookmark = Fabricate(:bookmark, account: user.account, status: status)
    expect(BookmarkQueries::Delete).to receive(:call).with(anything, id: bookmark.id).once.and_call_original
    allow(HomeTimelineDatabase).to receive(:with_unbookmark_writer).and_wrap_original do |writer, &write|
      writer.call do |db|
        allow(db.pg).to receive(:exec).and_wrap_original do |exec, sql, *args, &result|
          exec.call(sql, *args, &result).tap do
            raise PG::ConnectionBad, 'lost commit acknowledgement' if sql == 'COMMIT'
          end
        end
        write.call(db)
      end
    end

    expect { unbookmark }.to raise_error(ActiveRecord::ConnectionNotEstablished) do |error|
      expect(error.cause).to be_a(PG::ConnectionBad)
    end
    expect(BookmarkRepository.find_entry(bookmark.id)).to be_nil
  end

  it 'does not mutate on a wrong-scope request', :aggregate_failures do
    token.update!(scopes: 'read')
    bookmark = Fabricate(:bookmark, account: user.account, status: status)
    expect(BookmarkQueries::Delete).not_to receive(:call)
    expect(HomeTimelineDatabase).not_to receive(:with_unbookmark_writer)

    unbookmark

    expect(response).to have_http_status(:forbidden)
    expect(BookmarkRepository.find_entry(bookmark.id)).not_to be_nil
  end

  def unbookmark(target = status)
    url = "/api/v1/statuses/#{target.id}/unbookmark"
    headers
    ApplicationRecord.connection_pool.release_connection
    post url, headers: headers, env: { 'REQUEST_URI' => url }
  end
end
