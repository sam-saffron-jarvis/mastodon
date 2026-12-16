# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Unfavourite authorization and asynchronous removal', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:favourites'

  let(:status) { Fabricate(:status) }
  let(:path) { "/api/v1/statuses/#{status.id}/unfavourite" }

  it 'lets the owner remove a favourite from a now-hidden status without deleting yet', :aggregate_failures do
    favourite = Fabricate(:favourite, account: user.account, status: status)
    status.account.block!(user.account)

    request_unfavourite

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: status.id.to_s, favourited: false, favourites_count: 0)
    expect(UnfavouriteWorker).to have_enqueued_sidekiq_job(user.account.id, status.id).once
    expect(FavouriteRepository.fetch_entry(favourite.id)).to be_present
    expect(status.reload.favourites_count).to eq(1)
  end

  it 'keeps the count and enqueues nothing for a visible miss', :aggregate_failures do
    Fabricate(:favourite, status: status)

    request_unfavourite

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: status.id.to_s, favourited: false, favourites_count: 1)
    expect(UnfavouriteWorker.jobs).to be_empty
  end

  it 'does not use another actor’s favourite to bypass show authorization', :aggregate_failures do
    hidden = Fabricate(:status, visibility: :private)
    Fabricate(:favourite, status: hidden)

    request_unfavourite(url: "/api/v1/statuses/#{hidden.id}/unfavourite")

    expect(response).to have_http_status(:not_found)
    expect(UnfavouriteWorker.jobs).to be_empty
  end

  it 'does not enqueue if the favourited status is no longer kept', :aggregate_failures do
    favourite = Fabricate(:favourite, account: user.account, status: status)
    StatusFixture.write_row(status, deleted_at: Time.current)

    request_unfavourite

    expect(response).to have_http_status(:not_found)
    expect(FavouriteRepository.fetch_entry(favourite.id)).to be_present
    expect(UnfavouriteWorker.jobs).to be_empty
  end

  it 'does not enqueue for a missing status', :aggregate_failures do
    request_unfavourite(url: '/api/v1/statuses/1/unfavourite')

    expect(response).to have_http_status(:not_found)
    expect(UnfavouriteWorker.jobs).to be_empty
  end

  it 'cannot delete a favourite by passing a boost of the favourited original', :aggregate_failures do
    favourite = Fabricate(:favourite, account: user.account, status: status)
    boost = Fabricate(:status, reblog: status)

    request_unfavourite(url: "/api/v1/statuses/#{boost.id}/unfavourite?format=json")

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: boost.id.to_s, reblog: a_hash_including(id: status.id.to_s, favourited: true))
    expect(FavouriteRepository.fetch_entry(favourite.id)).to be_present
    expect(UnfavouriteWorker.jobs).to be_empty
  end

  it 'never reads the favourite or enqueues when the write scope is missing', :aggregate_failures do
    favourite = Fabricate(:favourite, account: user.account, status: status)
    token.update!(scopes: 'read')
    expect(Favourites::Queries::Find).not_to receive(:call)

    request_unfavourite

    expect(response).to have_http_status(:forbidden)
    expect(FavouriteRepository.fetch_entry(favourite.id)).to be_present
    expect(UnfavouriteWorker.jobs).to be_empty
  end

  it 'floors the prediction at zero with an already zero counter', :aggregate_failures do
    favourite = Fabricate(:favourite, account: user.account, status: status)
    StatusFixture.counts(status.reload.status_stat, favourites_count: 0)

    request_unfavourite

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(favourited: false, favourites_count: 0)
    expect(FavouriteRepository.fetch_entry(favourite.id)).to be_present
    expect(UnfavouriteWorker).to have_enqueued_sidekiq_job(user.account.id, status.id).once
  end

  it 'handles two responses while a remote favourite is queued and sends only one Undo', :aggregate_failures do
    remote = Fabricate(:remote_account, protocol: :activitypub)
    target = Fabricate(:status, account: remote)
    favourite = Fabricate(:favourite, account: user.account, status: target)
    notification = Fabricate(:notification, account: user.account, activity: favourite, type: :favourite)
    url = "/api/v1/statuses/#{target.id}/unfavourite"

    2.times do
      request_unfavourite(url:)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(favourited: false, favourites_count: 0)
    end

    expect(UnfavouriteWorker.jobs.pluck('args')).to eq([[user.account.id, target.id], [user.account.id, target.id]])
    expect(FavouriteRepository.fetch_entry(favourite.id)).to be_present
    expect(Notifications.exists?(notification.id)).to be(true)
    expect(ActivityPub::DeliveryWorker.jobs).to be_empty

    UnfavouriteWorker.drain

    expect(FavouriteRepository.fetch_entry(favourite.id)).to be_nil
    expect(Notifications.exists?(notification.id)).to be(false)
    expect(target.reload.favourites_count).to eq(0)
    expect(ActivityPub::DeliveryWorker).to have_enqueued_sidekiq_job(match_json_values(type: 'Undo'), user.account.id, remote.inbox_url).once
  end

  def request_unfavourite(url: path)
    post url, headers: headers
  end
end
