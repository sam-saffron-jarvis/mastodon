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

      expect { subject }.to(
        not_change { BookmarkRepository.find_entry(bookmark.id).updated_at }
          .and(not_change { BookmarkRepository.count_for_account(user.account.id) })
      )

      expect(response).to have_http_status(200)
      expect(response.parsed_body).to include(bookmarked: true)
    end

    it 'bookmarks the original status and shares the render lookup for both objects', :aggregate_failures do
      original = Fabricate(:status)
      boost = Fabricate(:status, reblog: original)

      events = capture_notifications('sql.qsql') { post "/api/v1/statuses/#{boost.id}/bookmark", headers: headers }

      expect(response).to have_http_status(200)
      expect(response.parsed_body).to include(id: boost.id.to_s, bookmarked: true, reblog: a_hash_including(id: original.id.to_s, bookmarked: true))
      expect(events.map { |event| event.payload[:label] }.grep('Bookmarks::Queries::Exists').size).to eq(2) # validation and render
      expect(BookmarkRepository.find(account_id: user.account.id, status_id: original.id)).to be_present
      expect(BookmarkRepository.count_for_account(user.account.id)).to eq(1)
    end

    it 'renders a legacy raw boost bookmark against the original flag, not the stored boost row', :aggregate_failures do
      original = Fabricate(:status)
      boost = Fabricate(:status, reblog: original)
      # Older/restored data may contain the raw key; a stored hit must not be
      # treated as proof that the original is bookmarked.
      account_id = user.account.id
      Qsql.source.with { |db| Bookmarks::Queries::Insert.call(db, account_id:, status_id: boost.id, now: Time.current.floor(6)) }

      post "/api/v1/statuses/#{boost.id}/bookmark", headers: headers

      expect(response).to have_http_status(200)
      expect(response.parsed_body).to include(bookmarked: false, reblog: a_hash_including(bookmarked: false))
      expect(BookmarkRepository.find(account_id: user.account.id, status_id: original.id)).to be_nil
    end

    it 'returns the stock validation error when a boost normalises to an existing bookmark' do
      original = Fabricate(:status)
      boost = Fabricate(:status, reblog: original)
      BookmarkRepository.create_or_find!(account: user.account, status: original)

      post "/api/v1/statuses/#{boost.id}/bookmark", headers: headers

      expect(response).to have_http_status(422)
      expect(response.parsed_body).to eq('error' => 'Validation failed: Status has already been taken')
      expect(BookmarkRepository.count_for_account(user.account.id)).to eq(1)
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

  describe 'typed bookmark write', use_transactional_tests: false, clean_committed_records: true do
    it 'inserts once through qsql and reuses the row on a duplicate', :aggregate_failures do
      status = Fabricate(:status)
      path = "/api/v1/statuses/#{status.id}/bookmark"

      first = bookmark_statements { post path, headers: headers }
      expect(response).to have_http_status(200)
      fresh_body = response.body
      expect(first.count { |sql| sql.include?('INSERT INTO bookmarks') }).to eq(1)

      repeat = bookmark_statements { post path, headers: headers }
      expect(repeat.count { |sql| sql.include?('INSERT INTO bookmarks') }).to eq(0)
      expect(response).to have_http_status(200)
      expect(response.body).to eq(fresh_body)
      expect(BookmarkRepository.count_for_account(user.account.id)).to eq(1)
    end
  end

  def bookmark_statements(&block)
    events = capture_notifications(/\A(?:sql\.active_record|sql\.qsql)\z/, &block)

    events.filter_map do |event|
      sql = event.payload[:sql]
      sql if !event.payload[:cached] && sql&.include?('bookmarks')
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
          BookmarkRepository.create_or_find!(account: user.account, status: status)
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
          BookmarkRepository.create_or_find!(account: user.account, status: status)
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

      expect(response).to have_http_status(200)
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

  describe 'typed unbookmark write', use_transactional_tests: false, clean_committed_records: true do
    it 'removes an existing bookmark even if the author blocks the viewer', :aggregate_failures do
      status = Fabricate(:status)
      status.account.block!(user.account)
      path = "/api/v1/statuses/#{status.id}/unbookmark"
      bookmark = Fabricate(:bookmark, account: user.account, status: status)

      statements = bookmark_statements { post path, headers: headers }

      expect(response).to have_http_status(200)
      expect(statements.count { |sql| sql.include?('DELETE FROM bookmarks') }).to eq(1)
      expect(BookmarkRepository.find_entry(bookmark.id)).to be_nil
    end
  end
end
