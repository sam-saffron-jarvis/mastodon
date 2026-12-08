# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Favourites', :inline_jobs do
  let(:user)    { Fabricate(:user) }
  let(:scopes)  { 'write:favourites' }
  let(:token)   { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: scopes) }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

  describe 'POST /api/v1/statuses/:status_id/favourite' do
    subject do
      post "/api/v1/statuses/#{status.id}/favourite", headers: headers
    end

    let(:status) { Fabricate(:status) }

    it_behaves_like 'forbidden for wrong scope', 'read read:favourites'

    context 'with public status' do
      it 'favourites the status successfully and includes updated json', :aggregate_failures do
        subject

        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(user.account.favourited?(status)).to be true

        expect(response.parsed_body).to match(
          a_hash_including(id: status.id.to_s, favourites_count: 1, favourited: true)
        )
      end
    end

    it 'does not notify or update statistics again for an existing favourite', inline_jobs: false do
      Fabricate(:favourite, account: user.account, status: status)
      allow(ActivityTracker).to receive(:increment)

      expect { subject }.to not_change(Favourite, :count)
        .and not_change(LocalNotificationWorker.jobs, :size)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(favourited: true, favourites_count: 1)
      expect(ActivityTracker).to_not have_received(:increment).with('activity:interactions')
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

      it 'favourites the status successfully', :aggregate_failures do
        subject

        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(user.account.favourited?(status)).to be true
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

  describe 'favourite write experiment', inline_jobs: false, use_transactional_tests: false, clean_committed_records: true do
    let(:status) { Fabricate(:status) }
    let(:path) { "/api/v1/statuses/#{status.id}/favourite" }
    let(:write_headers) { headers.merge('X-Qsql-Write' => '1') }

    around do |example|
      ClimateControl.modify(QSQL_WRITE_EXPERIMENT: '1') { example.run }
    end

    it 'does not probe qsql for fresh or duplicate favourites', :aggregate_failures do
      allow(ActivityTracker).to receive(:increment).and_call_original
      stock_event = ['native.write_spike', { endpoint: :status_favourite, path: :stock, reason: :unsupported_shape }]

      expect(favourite_write_events).to eq([stock_event])
      expect(response).to have_http_status(200)
      expect(response.parsed_body).to include(favourited: true, favourites_count: 1)
      stock_body = response.body
      favourite = Favourite.find_by!(account: user.account, status: status)

      expect(favourite_write_events).to eq([stock_event])
      expect(response).to have_http_status(200)
      expect(response.body).to eq(stock_body)
      expect(LocalNotificationWorker).to have_enqueued_sidekiq_job(status.account_id, favourite.id, 'Favourite', 'favourite').once
      expect(ActivityTracker).to have_received(:increment).with('activity:interactions').once
    end

    it 'still rejects an existing favourite when the viewer blocks the author', :aggregate_failures do
      favourite = Fabricate(:favourite, account: user.account, status: status)
      user.account.block!(status.account)

      expect { post path, headers: write_headers }.to not_change(Favourite, :count)
      expect(response).to have_http_status(403)
      expect(Favourite.exists?(favourite.id)).to be true
    end

    context 'when a reblog points to an already favourited status' do
      let(:original) { Fabricate(:status) }
      let(:status) { Fabricate(:status, reblog: original) }

      it 'keeps the stock validation error', :aggregate_failures do
        Fabricate(:favourite, account: user.account, status: original)

        expect { post path, headers: headers }.to not_change(Favourite, :count)
        expect(response).to have_http_status(422)
        stock_body = response.body

        expect { post path, headers: write_headers }.to not_change(Favourite, :count)
        expect(response).to have_http_status(422)
        expect(response.body).to eq(stock_body)
      end
    end

    # Ignore the serializer's independent filter, bookmark and conversation
    # mute reads; this probe only checks the favourite write dispatch.
    def favourite_write_events
      capture_notifications(/\A(?:native\.write_spike|sql\.qsql)\z/) { post path, headers: write_headers }
        .reject { |event| event.name == 'sql.qsql' && %w(FilterCacheQueries::Rules BookmarkQueries::Exists NativeConversationMuteQueries::Exists).include?(event.payload[:label]) }
        .map { |event| [event.name, event.payload] }
    end
  end

  describe 'POST /api/v1/statuses/:status_id/unfavourite' do
    subject do
      post "/api/v1/statuses/#{status.id}/unfavourite", headers: headers
    end

    let(:status) { Fabricate(:status) }

    it_behaves_like 'forbidden for wrong scope', 'read read:favourites'

    context 'with public status' do
      before do
        FavouriteService.new.call(user.account, status)
      end

      it 'unfavourites the status successfully and includes updated json', :aggregate_failures do
        subject

        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')

        expect(user.account.favourited?(status)).to be false

        expect(response.parsed_body).to match(
          a_hash_including(id: status.id.to_s, favourites_count: 0, favourited: false)
        )
      end
    end

    context 'when the requesting user was blocked by the status author' do
      before do
        FavouriteService.new.call(user.account, status)
        status.account.block!(user.account)
      end

      it 'unfavourites the status successfully and includes updated json', :aggregate_failures do
        subject

        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')

        expect(user.account.favourited?(status)).to be false

        expect(response.parsed_body).to match(
          a_hash_including(id: status.id.to_s, favourites_count: 0, favourited: false)
        )
      end
    end

    it 'enqueues removal before returning the predicted count without deleting the row', inline_jobs: false do
      Fabricate(:favourite, account: user.account, status: status)
      status.account.block!(user.account)

      expect { subject }.to not_change(Favourite, :count)
        .and enqueue_sidekiq_job(UnfavouriteWorker).with(user.account.id, status.id)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(favourited: false, favourites_count: 0)
    end

    context 'when status is not favourited' do
      it 'returns http success' do
        subject

        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end

    context 'with private status that was not favourited' do
      let(:status) { Fabricate(:status, visibility: :private) }

      it 'returns http not found' do
        subject

        expect(response).to have_http_status(404)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end
  end

  describe 'native unfavourite candidate', inline_jobs: false, use_transactional_tests: false, clean_committed_records: true do
    it 'leaves predicted serialization and asynchronous removal on stock', :aggregate_failures do
      status = Fabricate(:status)
      favourite = Fabricate(:favourite, account: user.account, status: status)
      status.account.block!(user.account)

      ClimateControl.modify(QSQL_WRITE_EXPERIMENT: '1') do
        events = capture_notifications('native.write_spike') do
          post "/api/v1/statuses/#{status.id}/unfavourite", headers: headers.merge('X-Qsql-Write' => '1')
        end
        expect(events.map(&:payload)).to eq([{ endpoint: :status_unfavourite, path: :stock, reason: :unsupported_shape }])
      end

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(favourited: false, favourites_count: 0)
      expect(UnfavouriteWorker).to have_enqueued_sidekiq_job(user.account.id, status.id).once
      expect(Favourite.exists?(favourite.id)).to be true
    end
  end
end
