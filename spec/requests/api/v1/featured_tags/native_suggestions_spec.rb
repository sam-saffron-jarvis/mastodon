# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed featured tag suggestions authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'read:accounts'

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'keeps suggestions scoped to the token owner, excluding their featured tags', :aggregate_failures do
    suggested = Fabricate(:tag)
    featured = Fabricate(:tag)
    foreign = Fabricate(:tag)
    other_account = Fabricate(:account)
    2.times do
      Fabricate(:status, account: user.account).tags << [suggested, featured]
      Fabricate(:status, account: other_account).tags << foreign
    end
    create_featured_tag(account: user.account, tag: featured)
    TagFollows.find_or_create!(account: user.account, tag: suggested)
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    read_suggestions

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to contain_exactly(include(id: suggested.id.to_s, following: true, featuring: false))
  end

  it 'keeps noncanonical query parameters on the stock path' do
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)

    read_suggestions('?limit=2')

    expect(response).to have_http_status(:ok)
  end

  context 'with a write-only scope' do
    let(:scopes) { 'write:accounts' }

    it 'rejects the token under the existing read scope requirement' do
      expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original

      read_suggestions

      expect(response).to have_http_status(:forbidden)
    end
  end

  def read_suggestions(query = '')
    path = "/api/v1/featured_tags/suggestions#{query}"
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    get path, headers: request_headers, env: { 'REQUEST_URI' => path }
  end
end
