# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Pins' do
  let(:user)    { Fabricate(:user) }
  let(:scopes)  { 'write:accounts' }
  let(:token)   { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: scopes) }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

  it 'pins and unpins normally with the retired write flags enabled', :aggregate_failures do
    status = Fabricate(:status, account: user.account)
    legacy_headers = headers.merge('X-Qsql-Write' => '1')

    ClimateControl.modify(QSQL_WRITE_EXPERIMENT: '1') do
      expect { post "/api/v1/statuses/#{status.id}/pin", headers: legacy_headers }
        .to enqueue_sidekiq_job(ActivityPub::RawDistributionWorker).with(match_json_values(type: 'Add'), user.account.id).once
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(id: status.id.to_s, pinned: true)
      expect(user.account.pinned?(status)).to be true

      expect { post "/api/v1/statuses/#{status.id}/unpin", headers: legacy_headers }
        .to enqueue_sidekiq_job(ActivityPub::RawDistributionWorker).with(match_json_values(type: 'Remove'), user.account.id).once
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(id: status.id.to_s, pinned: false)
      expect(user.account.pinned?(status)).to be false
    end
  end

  describe 'POST /api/v1/statuses/:status_id/pin' do
    subject do
      post "/api/v1/statuses/#{status.id}/pin", headers: headers
    end

    let(:status) { Fabricate(:status, account: user.account) }

    it_behaves_like 'forbidden for wrong scope', 'read read:accounts'

    context 'when the status is public' do
      it 'pins the status successfully and returns updated json', :aggregate_failures do
        subject

        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(user.account.pinned?(status)).to be true

        expect(response.parsed_body).to match(
          a_hash_including(id: status.id.to_s, pinned: true)
        )
        expect(ActivityPub::RawDistributionWorker)
          .to have_enqueued_sidekiq_job(match_json_values(type: 'Add'), user.account.id)
      end
    end

    context 'when the status is private' do
      let(:status) { Fabricate(:status, account: user.account, visibility: :private) }

      it 'pins the status successfully', :aggregate_failures do
        subject

        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(user.account.pinned?(status)).to be true
      end
    end

    context 'when the status belongs to somebody else' do
      let(:status) { Fabricate(:status) }

      it 'returns http unprocessable entity' do
        subject

        expect(response).to have_http_status(422)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end

    context 'when the status is already pinned', use_transactional_tests: false, clean_committed_records: true do
      before { Fabricate(:status_pin, status: status, account: user.account) }

      it 'rejects the duplicate without distributing a second Add even with the retired write flags' do
        ClimateControl.modify(QSQL_WRITE_EXPERIMENT: '1') do
          expect { post "/api/v1/statuses/#{status.id}/pin", headers: headers.merge('X-Qsql-Write' => '1') }
            .to_not enqueue_sidekiq_job(ActivityPub::RawDistributionWorker)
        end

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.parsed_body).to eq('error' => 'Duplicate record')
      end
    end

    context 'when the account is already at MAX status pins' do
      before { StatusPinValidator::PIN_LIMIT.times { Fabricate(:status_pin, account: user.account) } }

      it 'returns http unprocessable entity' do
        subject

        expect(response)
          .to have_http_status(422)
        expect(response.media_type)
          .to eq('application/json')
        expect(response.parsed_body)
          .to include(error: /already pinned the maximum/)
      end
    end

    context 'when the status does not exist' do
      it 'returns http not found' do
        post '/api/v1/statuses/-1/pin', headers: headers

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

  describe 'POST /api/v1/statuses/:status_id/unpin' do
    subject do
      post "/api/v1/statuses/#{status.id}/unpin", headers: headers
    end

    let(:status) { Fabricate(:status, account: user.account) }

    context 'when the status is pinned' do
      before do
        Fabricate(:status_pin, status: status, account: user.account)
      end

      it 'unpins the status successfully and includes updated json', :aggregate_failures do
        subject

        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(user.account.pinned?(status)).to be false

        expect(response.parsed_body).to match(
          a_hash_including(id: status.id.to_s, pinned: false)
        )
        expect(ActivityPub::RawDistributionWorker)
          .to have_enqueued_sidekiq_job(match_json_values(type: 'Remove'), user.account.id)
      end
    end

    it 'rewinds the cleanup cursor before distributing the Remove activity', use_transactional_tests: false, clean_committed_records: true do
      Fabricate(:status_pin, status: status, account: user.account)
      policy = Fabricate(:account_statuses_cleanup_policy, account: user.account)
      policy.record_last_inspected(status.id + 1)
      allow(ActivityPub::RawDistributionWorker).to receive(:perform_async) do |*|
        expect(policy.last_inspected).to eq(status.id)
        expect(StatusPins.exists?(account: user.account, status: status)).to be false
      end

      ClimateControl.modify(QSQL_WRITE_EXPERIMENT: '1') do
        post "/api/v1/statuses/#{status.id}/unpin", headers: headers.merge('X-Qsql-Write' => '1')
      end

      expect(response).to have_http_status(:ok)
      expect(ActivityPub::RawDistributionWorker).to have_received(:perform_async).once
    end

    context 'when the status is not pinned' do
      it 'returns http success' do
        subject

        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end

    context 'when the status does not exist' do
      it 'returns http not found' do
        post '/api/v1/statuses/-1/unpin', headers: headers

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
end
