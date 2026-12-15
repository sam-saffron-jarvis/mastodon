# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'API V1 Statuses Quotes' do
  let(:user) { Fabricate(:user) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: scopes) }

  describe 'GET /api/v1/statuses/:status_id/quotes' do
    subject do
      get "/api/v1/statuses/#{status.id}/quotes", headers: headers, params: { limit: 2 }.merge(cursors)
    end

    let(:scopes) { 'read:statuses' }
    let(:cursors) { {} }

    let(:status) { Fabricate(:status, account: user.account) }
    let!(:accepted_quote) { Fabricate(:quote, quoted_status: status, state: :accepted) }
    let!(:rejected_quote) { Fabricate(:quote, quoted_status: status, state: :rejected) }
    let!(:pending_quote) { Fabricate(:quote, quoted_status: status, state: :pending) }
    let!(:accepted_private_quote) { Fabricate(:quote, status: Fabricate(:status, visibility: :private), quoted_status: status, state: :accepted) }

    context 'with an OAuth token' do
      let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

      it_behaves_like 'forbidden for wrong scope', 'write write:statuses'

      it 'returns http success and statuses quoting this post' do
        subject

        expect(response)
          .to have_http_status(200)
          .and include_pagination_headers(
            prev: api_v1_status_quotes_url(limit: 2, since_id: accepted_private_quote.id),
            next: api_v1_status_quotes_url(limit: 2, max_id: accepted_quote.id)
          )
        expect(response.content_type)
          .to start_with('application/json')

        expect(response.parsed_body)
          .to contain_exactly(
            include(id: accepted_quote.status.id.to_s),
            include(id: accepted_private_quote.status.id.to_s)
          )

        expect(response.parsed_body)
          .to_not include(
            include(id: rejected_quote.status.id.to_s),
            include(id: pending_quote.status.id.to_s)
          )
      end

      it 'loads the current page authors in one batch' do
        expect(AccountQueries::FindMany).to receive(:call).with(
          anything, ids: [accepted_private_quote.account_id, accepted_quote.account_id]
        ).once.and_call_original

        subject

        expect(response).to have_http_status(200)
        expect(response.parsed_body.pluck(:account)).to match([
          a_hash_including(id: accepted_private_quote.account_id.to_s),
          a_hash_including(id: accepted_quote.account_id.to_s),
        ])
      end

      context 'with quote ID cursors' do
        let(:cursors) { { max_id: accepted_private_quote.id, since_id: accepted_quote.id - 1 } }

        it 'uses quote IDs rather than quoting status IDs as bounds' do
          subject

          expect(response).to have_http_status(200)
          expect(response.parsed_body.pluck(:id)).to eq [accepted_quote.status.id.to_s]
          expect(response).to include_pagination_headers(prev: api_v1_status_quotes_url(limit: 2, since_id: accepted_quote.id))
        end
      end

      shared_examples 'a pre-limit quote exclusion' do
        it 'excludes the account before taking the page, even for the quoted author' do
          newer_eligible_quote = Fabricate(:quote, quoted_status: status, state: :accepted)
          excluded_quote = Fabricate(:quote, status: Fabricate(:status, account: accepted_private_quote.account), quoted_status: status, state: :accepted)

          subject

          expect(response).to have_http_status(200)
          expect(response.parsed_body.pluck(:id)).to eq [newer_eligible_quote.status.id.to_s, accepted_quote.status.id.to_s]
          expect(response.parsed_body.pluck(:id)).not_to include(excluded_quote.status_id.to_s)
          expect(response).to include_pagination_headers(
            prev: api_v1_status_quotes_url(limit: 2, since_id: newer_eligible_quote.id),
            next: api_v1_status_quotes_url(limit: 2, max_id: accepted_quote.id)
          )
        end
      end

      context 'with a block by the viewer' do
        before { user.account.block!(accepted_private_quote.account) }

        it_behaves_like 'a pre-limit quote exclusion'
      end

      context 'with a block against the viewer' do
        before { accepted_private_quote.account.block!(user.account) }

        it_behaves_like 'a pre-limit quote exclusion'
      end

      context 'with a mute by the viewer' do
        before { user.account.mute!(accepted_private_quote.account) }

        it_behaves_like 'a pre-limit quote exclusion'
      end

      context 'with a different user than the post owner' do
        let(:status) { Fabricate(:status) }

        it 'does not enumerate quotes if the viewer cannot see the quoted status' do
          status.account.block!(user.account)
          expect(Quotes::Read).not_to receive(:accepted_statuses)

          subject

          expect(response).to have_http_status(404)
        end

        it 'returns http success and statuses but not private ones' do
          subject

          expect(response)
            .to have_http_status(200)
            .and include_pagination_headers(
              prev: api_v1_status_quotes_url(limit: 2, since_id: accepted_private_quote.id),
              next: api_v1_status_quotes_url(limit: 2, max_id: accepted_quote.id)
            )
          expect(response.content_type)
            .to start_with('application/json')

          expect(response.parsed_body)
            .to contain_exactly(
              include(id: accepted_quote.status.id.to_s)
            )

          expect(response.parsed_body)
            .to_not include(
              include(id: rejected_quote.status.id.to_s),
              include(id: pending_quote.status.id.to_s),
              include(id: accepted_private_quote.status.id.to_s)
            )
        end

        it 'includes a followers-only quoting post when the viewer follows its author' do
          user.account.follow!(accepted_private_quote.account)

          subject

          expect(response).to have_http_status(200)
          expect(response.parsed_body.pluck(:id)).to eq [accepted_private_quote.status_id.to_s, accepted_quote.status_id.to_s]
        end
      end
    end

    context 'without an OAuth token' do
      let(:headers) { {} }

      it 'returns http unauthorized' do
        subject

        expect(response).to have_http_status(401)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end
  end

  describe 'POST /api/v1/statuses/:status_id/quotes/:id/revoke' do
    subject do
      post "/api/v1/statuses/#{status.id}/quotes/#{quote.status.id}/revoke", headers: headers
    end

    let(:scopes) { 'write:statuses' }

    let(:status) { Fabricate(:status, account: user.account) }
    let!(:quote) { Fabricate(:quote, quoted_status: status, state: :accepted) }

    context 'with an OAuth token' do
      let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

      it_behaves_like 'forbidden for wrong scope', 'read read:statuses'

      context 'with a different user than the post owner' do
        let(:status) { Fabricate(:status) }

        it 'returns http forbidden' do
          subject

          expect(response).to have_http_status(403)
          expect(response.content_type)
            .to start_with('application/json')
        end
      end

      it 'does not revoke a quote through the URL of another status by the same owner' do
        other_status = Fabricate(:status, account: user.account)

        expect do
          post "/api/v1/statuses/#{other_status.id}/quotes/#{quote.status_id}/revoke", headers: headers
        end.not_to(change { quote.reload.state })

        expect(response).to have_http_status(404)
      end

      it 'revokes the quote and returns HTTP success' do
        expect { subject }
          .to change { quote.reload.state }.from('accepted').to('revoked')

        expect(response)
          .to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(response.parsed_body)
          .to match(
            a_hash_including(id: quote.status.id.to_s, quote: a_hash_including(state: 'revoked'))
          )
      end
    end

    context 'without an OAuth token' do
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
