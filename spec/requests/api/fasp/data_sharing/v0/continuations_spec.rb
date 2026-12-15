# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Api::Fasp::DataSharing::V0::Continuations', feature: :fasp do
  include ProviderRequestHelper

  describe 'POST /api/fasp/data_sharing/v0/backfill_requests/:id/continuations' do
    subject do
      post api_fasp_data_sharing_v0_backfill_request_continuation_path(backfill_request), headers:, as: :json
    end

    let(:provider) { Fabricate(:confirmed_fasp) }
    let(:backfill_request) { Fabricate(:fasp_backfill_request, fasp_provider: provider) }
    let(:headers) do
      request_authentication_headers(provider,
                                     url: api_fasp_data_sharing_v0_backfill_request_continuation_url(backfill_request),
                                     method: :post)
    end

    it_behaves_like 'forbidden for unconfirmed provider'

    context 'when another confirmed provider owns the request' do
      let(:backfill_request) { Fabricate(:fasp_backfill_request, fasp_provider: Fabricate(:confirmed_fasp)) }

      it 'does not enqueue a continuation for that request' do
        backfill_request
        expect { subject }.not_to change { Fasp::BackfillWorker.jobs.size }
        expect(response).to have_http_status(:not_found)
      end
    end

    it 'queues a job to continue the given backfill request' do
      subject
      expect(response).to have_http_status(204)
      expect(Fasp::BackfillWorker).to have_enqueued_sidekiq_job(backfill_request.id)
    end
  end
end
