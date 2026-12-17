# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Tag' do
  let(:user) { Fabricate(:user) }
  let(:scopes)  { 'read:statuses' }
  let(:token)   { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: scopes) }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

  describe 'GET /api/v1/timelines/tag/:hashtag' do
    subject do
      get "/api/v1/timelines/tag/#{hashtag}", headers: headers, params: params
    end

    shared_examples 'a successful request to the tag timeline' do
      it 'returns the expected statuses', :aggregate_failures do
        subject

        expect(response)
          .to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(response.parsed_body.pluck(:id))
          .to match_array(expected_statuses.map { |status| status.id.to_s })
          .and not_include(private_status.id)
      end
    end

    let(:account)         { Fabricate(:account) }
    let!(:private_status) { PostStatusService.new.call(account, visibility: :private, text: '#life could be a dream') }
    let!(:life_status)    { PostStatusService.new.call(account, text: 'tell me what is my #life without your #love') }
    let!(:war_status)     { PostStatusService.new.call(user.account, text: '#war, war never changes') }
    let!(:love_status)    { PostStatusService.new.call(account, text: 'what is #love?') }
    let(:params)          { {} }
    let(:hashtag)         { 'life' }

    it_behaves_like 'forbidden for wrong scope', 'profile'

    it 'hydrates media ownership and resolves following on the typed tag page without changing its links', :aggregate_failures do
      account.update!(locked: true, discoverable: true)
      user.account.follow!(account)
      owner = Fabricate(:account, suspended_at: Time.current)
      media = Fabricate(:media_attachment, status: life_status, account: owner)
      StatusFixture.write_row(life_status, ordered_media_attachment_ids: [media.id])
      request_headers = headers
      allow(HomeStatusPage).to receive(:project).and_call_original
      allow(Status).to receive(:instantiate).and_call_original

      queries = capture_notifications('sql.qsql') do
        get "/api/v1/timelines/tag/#{hashtag}", headers: request_headers, params: { limit: 1 }
      end

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.sole).to include(
        id: life_status.id.to_s,
        account: include(feature_approval: include(current_user: 'automatic')),
        media_attachments: [include(id: media.id.to_s, url: a_string_ending_with(media_proxy_path(media.id, :original)))]
      )
      expect(response).to include_pagination_headers(
        prev: api_v1_timelines_tag_url(hashtag, limit: 1, min_id: life_status.id),
        next: api_v1_timelines_tag_url(hashtag, limit: 1, max_id: life_status.id)
      )
      expect(Status).not_to have_received(:instantiate)
      expect(HomeStatusPage).to have_received(:project).with(array_including(have_attributes(id: life_status.id)), render_media: true)
      expect(queries.map { |event| event.payload[:label] }).to include(a_string_starting_with('NativeStatusReadQueries::TagPageRows'), 'HomeStatusRenderReadsQueries::Follows')
      expect(queries.count { |event| event.payload[:label] == 'HomeStatusRenderReadsQueries::Follows' }).to eq(1)
    end

    it 'preserves the renderer when the explicit native opt-in falls back', :aggregate_failures do
      collection = Fabricate(:collection, account: account)
      Fabricate(:tagged_object, status: life_status, object: collection)
      allow(HomeStatusPage).to receive(:preload).and_call_original

      events = capture_notifications('native.status_read') do
        get "/api/v1/timelines/tag/#{hashtag}", headers: headers.merge('X-Qsql-Native' => '1')
      end

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.pluck(:id)).to eq([life_status.id.to_s])
      expect(events.map { |event| event.payload[:path] }).to eq([:fallback])
      expect(HomeStatusPage).to have_received(:preload).with(anything, render_media: false)
    end

    context 'when given only one hashtag' do
      let(:expected_statuses) { [life_status] }

      it_behaves_like 'a successful request to the tag timeline'
    end

    context 'with any param' do
      let(:expected_statuses) { [life_status, love_status] }
      let(:params)            { { any: %(love) } }

      it_behaves_like 'a successful request to the tag timeline'
    end

    context 'with all param' do
      let(:expected_statuses) { [life_status] }
      let(:params)            { { all: %w(love) } }

      it_behaves_like 'a successful request to the tag timeline'
    end

    context 'with none param' do
      let(:expected_statuses) { [war_status] }
      let(:hashtag)           { 'war' }
      let(:params)            { { none: %w(life love) } }

      it_behaves_like 'a successful request to the tag timeline'
    end

    context 'with limit param' do
      let(:hashtag) { 'love' }
      let(:params)  { { limit: 1 } }

      it 'returns only the requested number of statuses' do
        subject

        expect(response.parsed_body.size).to eq(params[:limit])
      end

      it 'sets the correct pagination headers', :aggregate_failures do
        subject

        expect(response)
          .to include_pagination_headers(
            prev: api_v1_timelines_tag_url(limit: params[:limit], min_id: love_status.id),
            next: api_v1_timelines_tag_url(limit: params[:limit], max_id: love_status.id)
          )
        expect(response.content_type)
          .to start_with('application/json')
      end
    end

    context 'when the instance allows public preview' do
      context 'when the user is not authenticated' do
        let(:headers) { {} }
        let(:expected_statuses) { [life_status] }

        it_behaves_like 'a successful request to the tag timeline'
      end
    end

    context 'when the instance does not allow public preview' do
      before do
        Form::AdminSettings.new(local_topic_feed_access: 'authenticated', remote_topic_feed_access: 'authenticated').save
      end

      it_behaves_like 'forbidden for wrong scope', 'profile'

      context 'without an authentication token' do
        let(:headers) { {} }

        it 'returns http unprocessable entity' do
          subject

          expect(response).to have_http_status(422)
          expect(response.content_type)
            .to start_with('application/json')
        end
      end

      context 'when the user is authenticated' do
        let(:expected_statuses) { [life_status] }

        it_behaves_like 'a successful request to the tag timeline'
      end
    end
  end
end
