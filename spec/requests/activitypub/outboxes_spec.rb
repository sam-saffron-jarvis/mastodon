# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'ActivityPub Outboxes' do
  let!(:account) { Fabricate(:account) }

  before do
    Fabricate(:status, account: account, visibility: :public)
    Fabricate(:status, account: account, visibility: :unlisted)
    Fabricate(:status, account: account, visibility: :private)
    Fabricate(:status, account: account, visibility: :direct)
    Fabricate(:status, account: account, visibility: :limited)
  end

  describe 'GET #show' do
    context 'without signature' do
      subject { get account_outbox_path(account_username: account.username, page: page) }

      let(:remote_account) { nil }

      context 'with page not requested' do
        let(:page) { nil }

        it 'returns http success and correct media type and headers and items count' do
          subject

          expect(response)
            .to have_http_status(200)
            .and have_cacheable_headers

          expect(response.media_type)
            .to eq 'application/activity+json'
          expect(response.headers['Vary'])
            .to be_nil
          expect(response.parsed_body[:totalItems])
            .to eq 4
        end

        context 'when account is permanently suspended' do
          before do
            account.suspend!
            account.deletion_request.destroy
          end

          it 'returns http gone' do
            subject

            expect(response)
              .to have_http_status(410)
          end
        end

        context 'when account is temporarily suspended' do
          before { account.suspend! }

          it 'returns http forbidden' do
            subject

            expect(response)
              .to have_http_status(403)
          end
        end

        context 'when account is permanently deleted' do
          before do
            account.mark_deleted!
            account.deletion_request.destroy
          end

          it 'returns http gone' do
            subject

            expect(response)
              .to have_http_status(410)
          end
        end

        context 'when account is pending deletion' do
          before do
            account.mark_deleted!
          end

          it 'returns http forbidden' do
            subject

            expect(response)
              .to have_http_status(403)
          end
        end
      end

      context 'with page requested' do
        let(:page) { 'true' }

        it 'returns http success and correct media type and vary header and items' do
          subject

          expect(response)
            .to have_http_status(200)
            .and have_cacheable_headers

          expect(response.media_type)
            .to eq 'application/activity+json'
          expect(response.headers['Vary'])
            .to include 'Signature'

          expect(response.parsed_body)
            .to include(
              orderedItems: be_an(Array)
                .and(have_attributes(size: 2))
                .and(all(satisfy { |item| targets_public_collection?(item) }))
            )
        end

        context 'when account is permanently suspended' do
          before do
            account.suspend!
            account.deletion_request.destroy
          end

          it 'returns http gone' do
            subject

            expect(response)
              .to have_http_status(410)
          end
        end

        context 'when account is temporarily suspended' do
          before { account.suspend! }

          it 'returns http forbidden' do
            subject

            expect(response)
              .to have_http_status(403)
          end
        end

        context 'when account is permanently deleted' do
          before do
            account.mark_deleted!
            account.deletion_request.destroy
          end

          it 'returns http gone' do
            subject

            expect(response)
              .to have_http_status(410)
          end
        end

        context 'when account is pending deletion' do
          before do
            account.mark_deleted!
          end

          it 'returns http forbidden' do
            subject

            expect(response)
              .to have_http_status(403)
          end
        end
      end
    end

    context 'with signature' do
      subject { get account_outbox_path(account_username: account.username, page: page), headers: nil, sign_with: remote_account }

      let(:remote_account) { Fabricate(:account, domain: 'example.com') }
      let(:page) { 'true' }

      context 'when signed request account does not follow account' do
        it 'returns http success and correct media type and headers and items' do
          subject

          expect(response)
            .to have_http_status(200)
          expect(response.media_type)
            .to eq 'application/activity+json'
          expect(response.headers['Cache-Control'])
            .to eq 'private, no-store'

          expect(response.parsed_body)
            .to include(
              orderedItems: be_an(Array)
                .and(have_attributes(size: 2))
                .and(all(satisfy { |item| targets_public_collection?(item) }))
            )
        end
      end

      context 'when signed request account follows account' do
        before { remote_account.follow!(account) }

        it 'returns http success and correct media type and headers and items' do
          subject

          expect(response)
            .to have_http_status(200)
          expect(response.media_type)
            .to eq 'application/activity+json'
          expect(response.headers['Cache-Control'])
            .to eq 'private, no-store'

          expect(response.parsed_body)
            .to include(
              orderedItems: be_an(Array)
                .and(have_attributes(size: 3))
                .and(all(satisfy { |item| targets_public_collection?(item) || targets_followers_collection?(item, account) }))
            )
        end
      end

      context 'when signed request account is blocked' do
        before { account.block!(remote_account) }

        it 'returns http success and correct media type and headers and items' do
          subject

          expect(response)
            .to have_http_status(200)
          expect(response.media_type)
            .to eq 'application/activity+json'
          expect(response.headers['Cache-Control'])
            .to eq 'private, no-store'

          expect(response.parsed_body)
            .to include(
              orderedItems: be_an(Array).and(be_empty)
            )
        end
      end

      context 'when signed request account is domain blocked' do
        before { account.block_domain!(remote_account.domain) }

        it 'returns http success and correct media type and headers and items' do
          subject

          expect(response)
            .to have_http_status(200)
          expect(response.media_type)
            .to eq 'application/activity+json'
          expect(response.headers['Cache-Control'])
            .to eq 'private, no-store'

          expect(response.parsed_body)
            .to include(
              orderedItems: be_an(Array).and(be_empty)
            )
        end
      end
    end
  end

  describe 'native outbox pages' do
    let(:native_headers) { { 'X-Qsql-Native' => '1' } }

    it 'batches only eligible self-replies without changing a continuation' do
      first_note = Fabricate(:status, account: account, visibility: :unlisted)
      reblog = Fabricate(:status, account: account, reblog: Fabricate(:status), visibility: :public)
      second_note = Fabricate(:status, account: account, visibility: :public)
      third_note = Fabricate(:status, account: account, visibility: :public)
      cursor = Fabricate(:status, account: account)
      eligible = fabricate_self_replies(first_note)
      path = account_outbox_path(account_username: account.username, page: true, max_id: cursor.id, since_id: first_note.id - 1)

      stock_sql = outbox_sql { get path }
      expect(response).to have_http_status(200)
      stock = outbox_response
      items = response.parsed_body.fetch(:orderedItems)
      tag_manager = ActivityPub::TagManager.instance
      expect(items.pluck(:id)).to eq([third_note, second_note, reblog, first_note].map { |status| tag_manager.activity_uri_for(status) })
      expect(items.last.dig(:object, :replies, :first)).to include(
        items: eligible.first(5).map(&:uri),
        next: tag_manager.replies_uri_for(first_note, page: true, min_id: eligible[4].id)
      )
      expect(items.first.dig(:object, :replies, :first, :items)).to eq([])
      expect(stock_sql.grep(/"statuses"\."in_reply_to_id" =/).size).to eq(3)

      native_sql = outbox_sql { get path, headers: native_headers }
      expect(outbox_response).to eq(stock)
      expect(native_sql.grep(/NativeFederationReadQueries::PublicOutbox\[after,before,descending\]/).size).to eq(1)
      expect(native_sql.grep(/"statuses"\."in_reply_to_id" =/)).to be_empty
    end

    it 'preserves ascending selection and descending presentation for min_id' do
      stub_const('ActivityPub::OutboxesController::LIMIT', 2)
      cursor, first, second, = Array.new(4) { Fabricate(:status, account: account, visibility: :public) }
      path = account_outbox_path(account_username: account.username, page: true, min_id: cursor.id, since_id: second.id)
      get path
      expect(response).to have_http_status(200)
      stock = outbox_response
      tag_manager = ActivityPub::TagManager.instance
      expect(response.parsed_body).to include(
        orderedItems: [second, first].map { |status| a_hash_including(id: tag_manager.activity_uri_for(status)) },
        next: tag_manager.outbox_uri_for(account, page: true, max_id: first.id),
        prev: tag_manager.outbox_uri_for(account, page: true, min_id: second.id)
      )

      native_sql = outbox_sql { get path, headers: native_headers }
      expect(outbox_response).to eq(stock)
      expect(native_sql.grep(/NativeFederationReadQueries::PublicOutbox\[after\]/).size).to eq(1)
    end

    it 'keeps continuations with a Signature-Input header on the stock page query' do
      path = account_outbox_path(account_username: account.username, page: true)
      headers = { 'Signature-Input' => 'sig1=("@method")' }
      get path, headers: headers
      expect(response).to have_http_status(200)
      stock = outbox_response

      native_sql = outbox_sql { get path, headers: headers.merge(native_headers) }
      expect(outbox_response).to eq(stock)
      expect(native_sql.grep(/NativeFederationReadQueries::PublicOutbox/)).to be_empty
    end

    it 'keeps signed follower pages (including private entries) on the stock page query' do
      follower = Fabricate(:remote_account)
      follower.follow!(account)
      path = account_outbox_path(account_username: account.username, page: true)
      get path, headers: {}, sign_with: follower
      expect(response).to have_http_status(200)
      expect(response.headers['Cache-Control']).to eq('private, no-store')
      expect(response.parsed_body[:orderedItems].size).to eq(3)
      stock = outbox_response

      native_sql = outbox_sql { get path, headers: native_headers, sign_with: follower }
      expect(outbox_response).to eq(stock)
      expect(native_sql.grep(/NativeFederationReadQueries::PublicOutbox/)).to be_empty
      expect(native_sql.grep(/"statuses"\."in_reply_to_id" =/).size).to eq(3)
    end
  end

  private

  def fabricate_self_replies(status)
    Fabricate(:status, thread: status)
    Fabricate(:status, account: account, thread: status, visibility: :private)
    Fabricate(:status, account: account, thread: status, visibility: :direct)
    Fabricate(:status, account: account, thread: status).update_column(:deleted_at, Time.current)
    Array.new(6) { |index| Fabricate(:status, account: account, thread: status, visibility: index.even? ? :unlisted : :public) }
  end

  def outbox_response
    [response.status, response.body, response.headers.slice('Content-Type', 'Cache-Control', 'ETag', 'Vary', 'Link')]
  end

  def outbox_sql(&block)
    capture_notifications(/\Asql\.(active_record|qsql)\z/, &block).filter_map do |event|
      event.payload[:sql] unless event.payload[:cached]
    end
  end

  def ap_public_collection
    ActivityPub::TagManager::COLLECTIONS[:public]
  end

  def targets_public_collection?(item)
    item[:to].include?(ap_public_collection) || item[:cc].include?(ap_public_collection)
  end

  def targets_followers_collection?(item, account)
    item[:to].include?(
      ActivityPub::TagManager.instance.followers_uri_for(account)
    )
  end
end
