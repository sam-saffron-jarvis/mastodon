# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed search authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'read:search'

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'keeps account and hashtag results on the usual search path', :aggregate_failures do
    account = Fabricate(:account, username: 'qsql_search_author')
    tag = Fabricate(:tag, name: 'qsql_search')
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    search('q=qsql_search&resolve=true&limit=11')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(accounts: include(include(id: account.id.to_s)), hashtags: include(include(name: tag.name)))
  end

  it 'keeps the compose picker’s exact-match exception to review filtering', :aggregate_failures do
    tag = Fabricate(:tag, name: 'qsqlcompose')
    Fabricate(:tag, name: 'qsqlcomposenotreviewed')
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original

    search('type=hashtags&q=qsqlcompose&resolve=false&limit=4&exclude_unreviewed=true')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body[:hashtags]).to contain_exactly(include(name: tag.name))
  end

  it 'keeps requests with encoded search terms on the existing path', :aggregate_failures do
    tag = Fabricate(:tag, name: 'qsqlsearch')
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)

    search('q=%23qsqlsearch&type=hashtags')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body[:hashtags]).to include(include(name: tag.name))
  end

  def search(query)
    path = "/api/v2/search?#{query}"
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    get path, headers: request_headers, env: { 'REQUEST_URI' => path }
  end
end
