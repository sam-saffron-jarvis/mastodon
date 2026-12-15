# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'ActivityPub QuoteAuthorization endpoint' do
  let(:account) { Fabricate(:account, domain: nil) }
  let(:status) { Fabricate :status, account: account }
  let(:quote) { Fabricate(:quote, quoted_status: status, state: :accepted) }

  before { Fabricate :favourite, status: status }

  describe 'GET /accounts/:account_username/quote_authorizations/:quote_id' do
    context 'with an accepted quote' do
      it 'returns http success and activity json' do
        get account_quote_authorization_url(quote.quoted_account, quote)

        expect(response)
          .to have_http_status(200)
        expect(response.media_type)
          .to eq 'application/activity+json'

        expect(response.parsed_body)
          .to include(type: 'QuoteAuthorization')
      end
    end

    context 'with an incorrect quote authorization URL' do
      it 'returns http not found' do
        get account_quote_authorization_url(quote.account, quote)

        expect(response)
          .to have_http_status(404)
      end
    end

    context 'with an accepted self-quote of a followers-only post' do
      let(:status) { Fabricate(:status, account: account, visibility: :private) }
      let(:quote) { Fabricate(:quote, status: Fabricate(:status, account: account), quoted_status: status, state: :accepted) }

      it 'does not disclose the authorization to an anonymous requester' do
        get account_quote_authorization_url(quote.quoted_account, quote)

        expect(response).to have_http_status(404)
      end
    end

    it 'does not expose an authorization when the quoting status was discarded' do
      quote.status.discard!

      get account_quote_authorization_url(quote.quoted_account, quote)

      expect(response).to have_http_status(404)
    end

    it 'does not expose an authorization when the quoted status was discarded' do
      quote.quoted_status.discard!

      get account_quote_authorization_url(quote.quoted_account, quote)

      expect(response).to have_http_status(404)
    end

    context 'with authorized fetch enabled' do
      let(:signer) { Fabricate(:remote_account) }
      let(:path) { account_quote_authorization_path(quote.quoted_account, quote) }

      before { Setting.authorized_fetch = true }

      it 'requires a signed account request' do
        get path

        expect(response).to have_http_status(401)
      end

      it 'returns the precise authorization to a permitted remote signer without public caching' do
        get path, sign_with: signer

        expect(response).to have_http_status(200)
        expect(response.headers['Vary']).to include('Signature')
        expect(response.headers['Cache-Control']).not_to include('public')
        expect(response.parsed_body).to include(
          type: 'QuoteAuthorization',
          attributedTo: ActivityPub::TagManager.instance.uri_for(account),
          interactingObject: ActivityPub::TagManager.instance.uri_for(quote.status),
          interactionTarget: ActivityPub::TagManager.instance.uri_for(status)
        )
      end

      it 'does not disclose the authorization when the quoted author blocks the signer' do
        account.block!(signer)

        get path, sign_with: signer

        expect(response).to have_http_status(404)
      end

      it 'does not disclose the authorization when the quoted author blocks the signing domain' do
        account.block_domain!(signer.domain)

        get path, sign_with: signer

        expect(response).to have_http_status(404)
      end

      context 'with a followers-only quoted status' do
        let(:status) { Fabricate(:status, account: account, visibility: :private) }
        let(:quote) { Fabricate(:quote, status: Fabricate(:status, account: account), quoted_status: status, state: :accepted) }

        it 'requires the signing account to have access to the status' do
          get path, sign_with: signer
          expect(response).to have_http_status(404)

          Fabricate(:follow, account: signer, target_account: account)

          get path, sign_with: signer
          expect(response).to have_http_status(200)
          expect(response.headers['Cache-Control']).not_to include('public')
          expect(response.parsed_body).to include(interactionTarget: ActivityPub::TagManager.instance.uri_for(status))
        end
      end
    end

    context 'with a rejected quote' do
      before do
        quote.reject!
      end

      it 'returns http not found' do
        get account_quote_authorization_url(quote.quoted_account, quote)

        expect(response)
          .to have_http_status(404)
      end
    end
  end
end
