# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'API V1 Statuses Reblogs' do
  let(:user)  { Fabricate(:user) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: scopes) }
  let(:scopes)  { 'write:statuses' }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

  describe 'raw boost URLs and visibility' do
    let(:original) { Fabricate(:status) }

    it 'creates a boost of the original via a visible wrapper without creating a second edge', :aggregate_failures do
      existing_wrapper = Fabricate(:status, reblog: original)
      post "/api/v1/statuses/#{existing_wrapper.id}/reblog", headers: headers, params: { visibility: 'unlisted' }
      expect(response).to have_http_status(:ok)
      boost_id = response.parsed_body.fetch(:id)
      expect(response.parsed_body).to include(visibility: 'unlisted', reblog: include(id: original.id.to_s))

      post "/api/v1/statuses/#{original.id}/reblog", headers: headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(id: boost_id, visibility: 'unlisted')
      expect(Status.account_feed_statuses(user.account_id, limit: 2).map { |status| status.id.to_s }).to eq([boost_id])
      expect(original.reload.reblogs_count).to eq(2)
    end

    it 'does not normalize a wrapper passed to unreblog, but can remove the boost by original ID', :aggregate_failures do
      wrapper = Fabricate(:status, reblog: original)
      owned = ReblogService.new.call(user.account, original)
      FavouriteService.new.call(user.account, original)
      BookmarkRepository.create_or_find!(account: user.account, status: original)

      post "/api/v1/statuses/#{wrapper.id}/unreblog", headers: headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(id: wrapper.id.to_s, reblog: include(id: original.id.to_s, favourited: false, reblogged: false, bookmarked: false))
      expect(Status.find(owned.id)).not_to be_discarded
      expect(RemovalWorker).not_to have_enqueued_sidekiq_job

      post "/api/v1/statuses/#{original.id}/unreblog", headers: headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(id: original.id.to_s, favourited: true, reblogged: false, bookmarked: true)
      expect(Status.find_including_discarded!(owned.id)).to be_discarded
      expect(RemovalWorker).to have_enqueued_sidekiq_job(owned.id).once

      post "/api/v1/statuses/#{original.id}/unreblog", headers: headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(id: original.id.to_s, favourited: false, reblogged: false, bookmarked: false)
      expect(RemovalWorker).to have_enqueued_sidekiq_job(owned.id).once
    end

    it 'denies boost permission for a private target visible to the viewer as a follower', :aggregate_failures do
      private_status = Fabricate(:status, visibility: :private)
      user.account.follow!(private_status.account)

      post "/api/v1/statuses/#{private_status.id}/reblog", headers: headers

      expect(response).to have_http_status(:forbidden)
      expect(user.account).not_to be_reblogged(private_status)
      expect(ActivityPub::DistributionWorker).not_to have_enqueued_sidekiq_job
    end

    it 'returns no resource for a discarded target or a wrapper of it', :aggregate_failures do
      wrapper = Fabricate(:status, reblog: original)
      original.discard!

      [original, wrapper].each do |status|
        post "/api/v1/statuses/#{status.id}/reblog", headers: headers
        expect(response).to have_http_status(:not_found)
        post "/api/v1/statuses/#{status.id}/unreblog", headers: headers
        expect(response).to have_http_status(:not_found)
      end
      expect(Status.kept_count_for_account(user.account.id)).to eq(0)
      expect(RemovalWorker).not_to have_enqueued_sidekiq_job
    end
  end

  context 'with an oauth token' do
    describe 'POST /api/v1/statuses/:status_id/reblog' do
      let(:status) { Fabricate(:status, account: user.account) }

      before do
        post "/api/v1/statuses/#{status.id}/reblog", headers: headers
      end

      context 'with public status' do
        it 'reblogs the status', :aggregate_failures do
          expect(response).to have_http_status(200)
          expect(response.content_type)
            .to start_with('application/json')

          expect(status.reblogs.count).to eq 1

          expect(user.account.reblogged?(status)).to be true

          expect(response.parsed_body)
            .to include(
              reblog: include(
                id: status.id.to_s,
                reblogs_count: 1,
                reblogged: true
              )
            )
        end
      end

      context 'with private status of not-followed account' do
        let(:status) { Fabricate(:status, visibility: :private) }

        it 'returns http not found' do
          expect(response).to have_http_status(404)
          expect(response.content_type)
            .to start_with('application/json')
        end
      end
    end

    describe 'POST /api/v1/statuses/:status_id/unreblog', :inline_jobs do
      context 'with public status' do
        let(:status) { Fabricate(:status, account: user.account) }

        before do
          ReblogService.new.call(user.account, status)
          post "/api/v1/statuses/#{status.id}/unreblog", headers: headers
        end

        it 'destroys the reblog', :aggregate_failures do
          expect(response).to have_http_status(200)
          expect(response.content_type)
            .to start_with('application/json')

          expect(status.reblogs.count).to eq 0

          expect(user.account.reblogged?(status)).to be false

          expect(response.parsed_body)
            .to include(
              id: status.id.to_s,
              reblogs_count: 0,
              reblogged: false
            )
        end
      end

      context 'with public status when blocked by its author' do
        let(:status) { Fabricate(:status, account: user.account) }

        before do
          ReblogService.new.call(user.account, status)
          status.account.block!(user.account)
          post "/api/v1/statuses/#{status.id}/unreblog", headers: headers
        end

        it 'destroys the reblog', :aggregate_failures do
          expect(response).to have_http_status(200)
          expect(response.content_type)
            .to start_with('application/json')

          expect(status.reblogs.count).to eq 0

          expect(user.account.reblogged?(status)).to be false

          expect(response.parsed_body)
            .to include(
              id: status.id.to_s,
              reblogs_count: 0,
              reblogged: false
            )
        end
      end

      context 'with private status that was not reblogged' do
        let(:status) { Fabricate(:status, visibility: :private) }

        before do
          post "/api/v1/statuses/#{status.id}/unreblog", headers: headers
        end

        it 'returns http not found' do
          expect(response).to have_http_status(404)
          expect(response.content_type)
            .to start_with('application/json')
        end
      end
    end
  end
end
