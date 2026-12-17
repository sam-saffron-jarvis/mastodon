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
            AccountLifecycle::Availability.suspend!(account)
            account.deletion_request.destroy
          end

          it 'returns http gone' do
            subject

            expect(response)
              .to have_http_status(410)
          end
        end

        context 'when account is temporarily suspended' do
          before { AccountLifecycle::Availability.suspend!(account) }

          it 'returns http forbidden' do
            subject

            expect(response)
              .to have_http_status(403)
          end
        end

        context 'when account is permanently deleted' do
          before do
            AccountLifecycle::Availability.request_deletion!(account)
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
            AccountLifecycle::Availability.request_deletion!(account)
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
            AccountLifecycle::Availability.suspend!(account)
            account.deletion_request.destroy
          end

          it 'returns http gone' do
            subject

            expect(response)
              .to have_http_status(410)
          end
        end

        context 'when account is temporarily suspended' do
          before { AccountLifecycle::Availability.suspend!(account) }

          it 'returns http forbidden' do
            subject

            expect(response)
              .to have_http_status(403)
          end
        end

        context 'when account is permanently deleted' do
          before do
            AccountLifecycle::Availability.request_deletion!(account)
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
            AccountLifecycle::Availability.request_deletion!(account)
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

  describe 'outbox pages' do
    it 'batches only eligible self-replies without changing a continuation', :aggregate_failures do
      first_note = Fabricate(:status, account: account, visibility: :unlisted)
      reblog = Fabricate(:status, account: account, reblog: Fabricate(:status), visibility: :public)
      second_note = Fabricate(:status, account: account, visibility: :public)
      third_note = Fabricate(:status, account: account, visibility: :public)
      cursor = Fabricate(:status, account: account)
      eligible = fabricate_self_replies(first_note)
      path = account_outbox_path(account_username: account.username, page: true, max_id: cursor.id, since_id: first_note.id - 1)

      labels = outbox_queries { get path }

      expect(response).to have_http_status(200)
      items = response.parsed_body.fetch(:orderedItems)
      tag_manager = ActivityPub::TagManager.instance
      expect(items.pluck(:id)).to eq([third_note, second_note, reblog, first_note].map { |status| tag_manager.activity_uri_for(status) })
      expect(items.last.dig(:object, :replies, :first)).to include(
        items: eligible.first(5).map(&:uri),
        next: tag_manager.replies_uri_for(first_note, page: true, min_id: eligible[4].id)
      )
      expect(items.first.dig(:object, :replies, :first, :items)).to eq([])
      expect(labels.grep(/AccountProfiles::Queries::AccountStatuses/).size).to eq(1)
      expect(labels.grep('FederationReplies::Queries::OutboxSelfReplies').size).to eq(1)
      expect(labels).not_to include('StatusGraphQueries::SelfRepliesForStatus')
    end

    it 'selects the next IDs in ascending order and presents them newest first', :aggregate_failures do
      stub_const('ActivityPub::OutboxesController::LIMIT', 2)
      cursor, first, second, = Array.new(4) { Fabricate(:status, account: account, visibility: :public) }
      path = account_outbox_path(account_username: account.username, page: true, min_id: cursor.id, since_id: second.id)

      get path

      expect(response).to have_http_status(200)
      tag_manager = ActivityPub::TagManager.instance
      expect(response.parsed_body).to include(
        orderedItems: [second, first].map { |status| a_hash_including(id: tag_manager.activity_uri_for(status)) },
        next: tag_manager.outbox_uri_for(account, page: true, max_id: first.id),
        prev: tag_manager.outbox_uri_for(account, page: true, min_id: second.id)
      )
    end

    it 'preserves the public page and its continuations when a Signature-Input header supplies no verified account' do
      path = account_outbox_path(account_username: account.username, page: true)
      get path
      expect(response).to have_http_status(200)
      public_page = outbox_response

      get path, headers: { 'Signature-Input' => 'sig1=("@method")' }

      expect(outbox_response).to eq(public_page)
    end

    it 'batches replies to the signed follower page without exposing the private status anonymously', :aggregate_failures do
      follower = Fabricate(:remote_account)
      follower.follow!(account)
      private_status = Fabricate(:status, account: account, visibility: :private)
      private_id = ActivityPub::TagManager.instance.activity_uri_for(private_status)
      path = account_outbox_path(account_username: account.username, page: true)

      labels = outbox_queries { get path, sign_with: follower }

      expect(response).to have_http_status(200)
      expect(response.headers['Cache-Control']).to eq('private, no-store')
      expect(response.parsed_body[:orderedItems].pluck(:id)).to include(private_id)
      expect(labels.grep('FederationReplies::Queries::OutboxSelfReplies').size).to eq(1)
      expect(labels).not_to include('StatusGraphQueries::SelfRepliesForStatus')

      get path

      expect(response).to have_http_status(200)
      expect(response.parsed_body[:orderedItems].pluck(:id)).not_to include(private_id)
    end
  end

  private

  def fabricate_self_replies(status)
    Fabricate(:status, thread: status)
    Fabricate(:status, account: account, thread: status, visibility: :private)
    Fabricate(:status, account: account, thread: status, visibility: :direct)
    StatusFixture.write_row(Fabricate(:status, account:, thread: status), deleted_at: Time.current)
    Array.new(6) { |index| Fabricate(:status, account: account, thread: status, visibility: index.even? ? :unlisted : :public) }
  end

  def outbox_response
    [response.status, response.body, response.headers.slice('Content-Type', 'Cache-Control', 'ETag', 'Vary', 'Link')]
  end

  def outbox_queries(&block)
    capture_notifications('sql.qsql', &block).filter_map { |event| event.payload[:label] }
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
