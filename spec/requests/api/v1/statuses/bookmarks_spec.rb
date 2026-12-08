# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Bookmarks' do
  let(:user)    { Fabricate(:user) }
  let(:scopes)  { 'write:bookmarks' }
  let(:token)   { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: scopes) }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

  describe 'POST /api/v1/statuses/:status_id/bookmark' do
    subject do
      post "/api/v1/statuses/#{status.id}/bookmark", headers: headers
    end

    let(:status) { Fabricate(:status) }

    it_behaves_like 'forbidden for wrong scope', 'read'

    context 'with public status' do
      it 'bookmarks the status successfully and includes updated json', :aggregate_failures do
        subject

        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(user.account.bookmarked?(status)).to be true

        expect(response.parsed_body).to match(
          a_hash_including(id: status.id.to_s, bookmarked: true)
        )
      end
    end

    it 'is idempotent for an already bookmarked status' do
      bookmark = Fabricate(:bookmark, account: user.account, status: status)

      expect { subject }.to not_change { bookmark.reload.updated_at }
        .and not_change(Bookmark, :count)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(bookmarked: true)
    end

    it 'bookmarks the original status when the target is a boost' do
      original = Fabricate(:status)
      boost = Fabricate(:status, reblog: original)

      post "/api/v1/statuses/#{boost.id}/bookmark", headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(id: boost.id.to_s, bookmarked: true)
      expect(user.account.bookmarks.pluck(:status_id)).to eq([original.id])
    end

    context 'with private status of not-followed account' do
      let(:status) { Fabricate(:status, visibility: :private) }

      it 'returns http not found' do
        subject

        expect(response).to have_http_status(404)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end

    context 'with private status of followed account' do
      let(:status) { Fabricate(:status, visibility: :private) }

      before do
        user.account.follow!(status.account)
      end

      it 'bookmarks the status successfully', :aggregate_failures do
        subject

        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(user.account.bookmarked?(status)).to be true
      end
    end

    context 'when the status does not exist' do
      it 'returns http not found' do
        post '/api/v1/statuses/-1/bookmark', headers: headers

        expect(response).to have_http_status(404)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end

    context 'without an authorization header' do
      let(:headers) { {} }

      it 'returns http unauthorized' do
        subject

        expect(response).to have_http_status(401)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end
  end

  describe 'bookmark creation with the native write experiment', use_transactional_tests: false do
    after { DatabaseCleaner.clean_with(:deletion, except: %w(settings user_roles username_blocks)) }

    it 'uses the stock statements for both fresh and duplicate bookmarks', :aggregate_failures do
      status = Fabricate(:status)
      path = "/api/v1/statuses/#{status.id}/bookmark"
      write_headers = headers.merge('X-Qsql-Write' => '1')

      ClimateControl.modify(QSQL_WRITE_EXPERIMENT: '1') do
        stock_fresh = bookmark_statements { post path, headers: headers }
        expect(response).to have_http_status(200)
        stock_body = response.body
        stock_repeat = bookmark_statements { post path, headers: headers }
        expect(stock_fresh.grep(/\AINSERT INTO "bookmarks"/).size).to eq(1)
        expect(stock_repeat).to include(start_with('SELECT')).and all(start_with('SELECT'))
        Bookmark.find_by!(account: user.account, status: status).destroy!

        expect(bookmark_statements { post path, headers: write_headers }).to eq(stock_fresh)
        expect(response).to have_http_status(200)
        expect(response.body).to eq(stock_body)
        bookmark = Bookmark.find_by!(account: user.account, status: status)

        expect(bookmark_statements { post path, headers: write_headers }).to eq(stock_repeat)
        expect(response).to have_http_status(200)
        expect(response.body).to eq(stock_body)
        expect(user.account.bookmarks.pluck(:id)).to eq([bookmark.id])
      end
    end

    def bookmark_statements(&block)
      events = capture_notifications(/\A(?:sql\.active_record|sql\.qsql|native\.write_spike)\z/, &block)
      expect(events.map(&:name).uniq).to eq(['sql.active_record'])

      events.filter_map do |event|
        sql = event.payload[:sql]
        sql if !event.payload[:cached] && sql&.include?('"bookmarks"')
      end
    end
  end

  describe 'POST /api/v1/statuses/:status_id/unbookmark' do
    subject do
      post "/api/v1/statuses/#{status.id}/unbookmark", headers: headers
    end

    let(:status) { Fabricate(:status) }

    it_behaves_like 'forbidden for wrong scope', 'read'

    context 'with public status' do
      context 'when the status was previously bookmarked' do
        before do
          Bookmark.find_or_create_by!(account: user.account, status: status)
        end

        it 'unbookmarks the status successfully and includes updated json', :aggregate_failures do
          subject

          expect(response).to have_http_status(200)
          expect(response.content_type)
            .to start_with('application/json')
          expect(user.account.bookmarked?(status)).to be false

          expect(response.parsed_body).to match(
            a_hash_including(id: status.id.to_s, bookmarked: false)
          )
        end
      end

      context 'when the requesting user was blocked by the status author' do
        let(:status) { Fabricate(:status) }

        before do
          Bookmark.find_or_create_by!(account: user.account, status: status)
          status.account.block!(user.account)
        end

        it 'unbookmarks the status successfully and includes updated json', :aggregate_failures do
          subject

          expect(response).to have_http_status(200)
          expect(response.content_type)
            .to start_with('application/json')
          expect(user.account.bookmarked?(status)).to be false

          expect(response.parsed_body).to match(
            a_hash_including(id: status.id.to_s, bookmarked: false)
          )
        end
      end

      context 'when the status is not bookmarked' do
        it 'returns http success' do
          subject

          expect(response).to have_http_status(200)
          expect(response.content_type)
            .to start_with('application/json')
        end
      end
    end

    it 'rewinds the cleanup cursor when removing a bookmark on a self-authored status' do
      own_status = Fabricate(:status, account: user.account)
      Fabricate(:bookmark, account: user.account, status: own_status)
      policy = Fabricate(:account_statuses_cleanup_policy, account: user.account)
      policy.record_last_inspected(own_status.id + 1)

      post "/api/v1/statuses/#{own_status.id}/unbookmark", headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(bookmarked: false)
      expect(policy.last_inspected).to eq(own_status.id)
    end

    context 'with private status that was not bookmarked' do
      let(:status) { Fabricate(:status, visibility: :private) }

      it 'returns http not found' do
        subject

        expect(response).to have_http_status(404)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end
  end

  describe 'native unbookmark candidate', use_transactional_tests: false do
    after { DatabaseCleaner.clean_with(:deletion, except: %w(settings user_roles username_blocks)) }

    it 'removes an existing bookmark even if the author blocks the viewer', :aggregate_failures do
      status = Fabricate(:status)
      status.account.block!(user.account)
      path = "/api/v1/statuses/#{status.id}/unbookmark"
      Fabricate(:bookmark, account: user.account, status: status)
      post path, headers: headers
      expect(response).to have_http_status(:ok)
      stock_body = response.body

      bookmark = Fabricate(:bookmark, account: user.account, status: status)
      ClimateControl.modify(QSQL_WRITE_EXPERIMENT: '1') do
        events = capture_notifications(/\A(?:native\.write_spike|sql\.qsql)\z/) { post path, headers: headers.merge('X-Qsql-Write' => '1') }
        expect(events.map(&:payload)).to include(a_hash_including(label: 'NativeBookmarkWriteQueries::Delete'), { endpoint: :status_unbookmark, path: :native, reason: :supported })
      end
      expect(response).to have_http_status(:ok)
      expect(response.body).to eq(stock_body)
      expect(Bookmark.exists?(bookmark.id)).to be false
    end
  end
end
