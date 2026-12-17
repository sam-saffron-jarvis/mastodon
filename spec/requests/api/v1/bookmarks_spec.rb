# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Bookmarks' do
  include_context 'with API authentication', oauth_scopes: 'read:bookmarks'

  describe 'GET /api/v1/bookmarks' do
    subject do
      get '/api/v1/bookmarks', headers: headers, params: params
    end

    let(:params)     { {} }
    let!(:bookmarks) { Fabricate.times(2, :bookmark, account: user.account) }

    let(:expected_response) do
      bookmarks.map do |bookmark|
        a_hash_including(id: bookmark.status.id.to_s, account: a_hash_including(id: bookmark.status.account.id.to_s))
      end
    end

    it_behaves_like 'forbidden for wrong scope', 'write'

    it 'returns http success and the bookmarked statuses' do
      subject

      expect(response).to have_http_status(200)
      expect(response.content_type)
        .to start_with('application/json')
      expect(response.parsed_body).to match_array(expected_response)
    end

    it 'resolves quote policies with one batched follow read for the page', :aggregate_failures do
      policy = (InteractionPolicy::POLICY_FLAGS[:followers] << 16) | InteractionPolicy::POLICY_FLAGS[:following]
      followed = Fabricate(:account)
      stranger = Fabricate(:account)
      user.account.follow!(followed)
      allowed = Fabricate(:status, account: followed, quote_approval_policy: policy)
      denied = Fabricate(:status, account: stranger, quote_approval_policy: policy)
      Fabricate(:bookmark, account: user.account, status: allowed)
      Fabricate(:bookmark, account: user.account, status: denied)

      events = capture_notifications('sql.qsql') { subject }

      expect(response).to have_http_status(200)
      rendered = response.parsed_body.index_by { |entry| entry[:id] }
      expect(rendered.dig(allowed.id.to_s, :quote_approval, :current_user)).to eq('automatic')
      expect(rendered.dig(denied.id.to_s, :quote_approval, :current_user)).to eq('denied')
      labels = events.map { |event| event.payload[:label] }
      expect(labels.count('HomeStatusRenderReadsQueries::Follows')).to eq(1)
      expect(labels).not_to include('HomeStatusPageQueries::Follows')
    end

    context 'with limit param' do
      let(:params) { { limit: 1 } }

      it 'paginates correctly', :aggregate_failures do
        subject

        expect(response.parsed_body.size)
          .to eq(params[:limit])

        expect(response.content_type)
          .to start_with('application/json')
        expect(response)
          .to include_pagination_headers(
            prev: api_v1_bookmarks_url(limit: params[:limit], min_id: bookmarks.last.id),
            next: api_v1_bookmarks_url(limit: params[:limit], max_id: bookmarks.second.id)
          )
      end
    end

    context 'without the authorization header' do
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
