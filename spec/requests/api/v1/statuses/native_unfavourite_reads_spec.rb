# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Opt-in unfavourite reads', inline_jobs: false do
  subject(:unfavourite) { post path, headers: headers, env: { 'REQUEST_URI' => path } }

  let(:user) { Fabricate(:user) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'write:favourites') }
  let(:status) { Fabricate(:status) }
  let(:path) { "/api/v1/statuses/#{status.id}/unfavourite" }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}", 'X-Qsql-Write' => '1' } }

  around do |example|
    ClimateControl.modify(QSQL_UNFAVOURITE_AUTH_EXPERIMENT: '1') { example.run }
  end

  before do
    # Exercise typed queries on the test connection without shared bearer auth.
    allow(HomeTimelineDatabase).to receive(:status_creation_reader_available?).and_return(true)
  end

  it 'uses the hit without show authorization and queues one removal without deleting', :aggregate_failures do
    favourite = Fabricate(:favourite, account: user.account, status: status)
    status.account.block!(user.account)
    expect(FavouriteRepository).not_to receive(:find)
    expect(NativeUnfavouriteReadQueries::KeptStatus).to receive(:call).with(anything, id: status.id).once.and_call_original

    unfavourite

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: status.id.to_s, favourited: false, favourites_count: 0)
    expect(UnfavouriteWorker).to have_enqueued_sidekiq_job(user.account.id, status.id).once
    expect(FavouriteRepository.fetch_entry(favourite.id)).not_to be_nil
    expect(status.reload.favourites_count).to eq(1)
  end

  it 'keeps the count and enqueues nothing for a visible miss', :aggregate_failures do
    Fabricate(:favourite, status: status)
    expect(FavouriteRepository).not_to receive(:find)
    expect(NativeUnfavouriteReadQueries::KeptStatus).to receive(:call).with(anything, id: status.id).once.and_call_original

    unfavourite

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: status.id.to_s, favourited: false, favourites_count: 1)
    expect(UnfavouriteWorker.jobs).to be_empty
  end

  context 'with a private status and no favourite' do
    let(:status) { Fabricate(:status, visibility: :private) }

    it 'still runs show authorization on the miss', :aggregate_failures do
      expect(NativeUnfavouriteReadQueries::KeptStatus).to receive(:call).with(anything, id: status.id).once.and_call_original

      unfavourite

      expect(response).to have_http_status(:not_found)
      expect(UnfavouriteWorker.jobs).to be_empty
    end
  end

  it 'uses the stock not-found lookup when the kept row is absent on a miss', :aggregate_failures do
    status.discard
    expect(Status).to receive(:find).with(status.id.to_s).once.and_call_original

    unfavourite

    expect(response).to have_http_status(:not_found)
    expect(UnfavouriteWorker.jobs).to be_empty
  end

  it 'falls back at the same checkpoints when the entry read is unavailable and the status read returns no row', :aggregate_failures do
    favourite = Fabricate(:favourite, account: user.account, status: status)
    allow(HomeTimelineDatabase).to receive(:read_status_creation).and_call_original
    allow(HomeTimelineDatabase).to receive(:read_status_creation).with(ApplicationRecord).and_return(nil)
    allow(NativeUnfavouriteReadQueries::KeptStatus).to receive(:call).and_return(nil)
    expect(FavouriteRepository).to receive(:find).with(account_id: user.account.id, status_id: status.id.to_s).once.and_call_original
    expect(Status).to receive(:find_by).with(id: status.id).once.and_call_original

    unfavourite

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(favourited: false, favourites_count: 0)
    expect(UnfavouriteWorker).to have_enqueued_sidekiq_job(user.account.id, status.id).once
    expect(FavouriteRepository.fetch_entry(favourite.id)).not_to be_nil
  end

  it 'retains the typed entry hit when the kept status read has to fall back', :aggregate_failures do
    Fabricate(:favourite, account: user.account, status: status)
    status.account.block!(user.account)
    allow(NativeUnfavouriteReadQueries::KeptStatus).to receive(:call).and_return(nil)
    expect(FavouriteRepository).not_to receive(:find)
    expect(Status).to receive(:find_by).with(id: status.id).once.and_call_original

    unfavourite

    expect(response).to have_http_status(:ok)
    expect(UnfavouriteWorker).to have_enqueued_sidekiq_job(user.account.id, status.id).once
  end

  context 'with a noncanonical request target' do
    let(:path) { "/api/v1/statuses/#{status.id}/unfavourite?format=json" }

    it 'leaves the request on the stock path' do
      expect(NativeUnfavouriteReads).not_to receive(:find_entry)
      expect(NativeUnfavouriteReadQueries::KeptStatus).not_to receive(:call)

      unfavourite

      expect(response).to have_http_status(:ok)
    end
  end

  it 'uses the native entry and status reads on an ordinary bearer request', :aggregate_failures, :clean_committed_records, use_transactional_tests: false do
    # The direct reader observes committed rows, not the Rails test transaction.
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    favourite = Fabricate(:favourite, account: user.account, status: status)
    status.account.block!(user.account)
    expect(FavouriteRepository).not_to receive(:find)
    expect(FavouriteQueries::Find).to receive(:call).with(anything, account_id: user.account_id, status_id: status.id).once.and_call_original
    expect(NativeUnfavouriteReadQueries::KeptStatus).to receive(:call).with(anything, id: status.id).once.and_call_original

    ClimateControl.modify(QSQL_UNFAVOURITE_AUTH_EXPERIMENT: nil) do
      post path, headers: headers.except('X-Qsql-Write'), env: { 'REQUEST_URI' => path }
    end

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(favourited: false, favourites_count: 0)
    expect(UnfavouriteWorker).to have_enqueued_sidekiq_job(user.account.id, status.id).once
    expect(FavouriteRepository.fetch_entry(favourite.id)).not_to be_nil
    expect(status.reload.favourites_count).to eq(1)
  end

  context 'without the opt-in marker' do
    let(:headers) { super().except('X-Qsql-Write') }

    it 'does not enter the typed read path' do
      expect(NativeUnfavouriteReads).not_to receive(:find_entry)
      expect(NativeUnfavouriteReadQueries::KeptStatus).not_to receive(:call)

      unfavourite

      expect(response).to have_http_status(:ok)
    end
  end

  context 'without write scope' do
    let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'read') }

    it 'never reaches the typed reads', :aggregate_failures do
      expect(NativeUnfavouriteReads).not_to receive(:find_entry)
      expect(NativeUnfavouriteReadQueries::KeptStatus).not_to receive(:call)

      unfavourite

      expect(response).to have_http_status(:forbidden)
      expect(UnfavouriteWorker.jobs).to be_empty
    end
  end
end
