# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Filter API persistence' do
  include_context 'with API authentication', oauth_scopes: 'read:filters write:filters'

  let(:repository) { FilterRepository.new(user.account) }
  let(:category) { Fabricate(:custom_filter, account: user.account, title: 'category') }
  let(:keyword) { repository.create_keyword!(category.id, keyword: 'first') }

  it 'rolls back the v1 keyword write if category metadata changes on a multi-keyword filter', :aggregate_failures do
    repository.create_keyword!(category.id, keyword: 'second')
    keyword
    allow(redis).to receive(:publish).and_call_original

    put "/api/v1/filters/#{keyword.id}", headers: headers, params: { phrase: 'changed' }

    expect(response).to have_http_status(422)
    expect(response.parsed_body).to eq('error' => I18n.t('filters.errors.deprecated_api_multiple_keywords'))
    expect(repository.keyword(keyword.id).keyword).to eq('first')
    expect(repository.find(category.id).title).to eq('category')
    expect(redis).to_not have_received(:publish).with("timeline:#{user.account.id}", anything)
  end

  it 'can edit v1 keyword metadata and delete the v1 keyword without destroying its category', :aggregate_failures do
    second = repository.create_keyword!(category.id, keyword: 'second')
    status = Fabricate(:status)
    rule = repository.create_status_rule!(category.id, status_id: status.id)

    put "/api/v1/filters/#{keyword.id}", headers: headers, params: { whole_word: false }

    expect(response).to have_http_status(200)
    expect(response.parsed_body).to include(id: keyword.id.to_s, phrase: 'first', whole_word: false)

    delete "/api/v1/filters/#{keyword.id}", headers: headers
    delete "/api/v1/filters/#{second.id}", headers: headers

    expect(response).to have_http_status(200)
    expect(repository.find(category.id).keywords).to be_empty
    expect(repository.status_rule(rule.id).status_id).to eq(status.id)
  end

  it 'changes, removes and adds nested rules in one v2 request without touching expiry', :aggregate_failures do
    at = 1.hour.ago.change(usec: 0)
    repository.update!(category.id, expires_at: at)
    doomed = repository.create_keyword!(category.id, keyword: 'doomed')
    attributes = [{ id: keyword.id, keyword: 'updated' }, { id: doomed.id, _destroy: true }, { keyword: '#Café', whole_word: false }]

    queries = capture_notifications('sql.qsql') do
      put "/api/v2/filters/#{category.id}", headers: headers, params: { filter_action: 'blur', keywords_attributes: attributes }, as: :json
    end

    expect(response).to have_http_status(200)
    expect(response.parsed_body).to include(filter_action: 'blur', expires_at: at.utc.iso8601(3), keywords: contain_exactly(
      include(id: keyword.id.to_s, keyword: 'updated', whole_word: true),
      include(keyword: '#Café', whole_word: false)
    ))
    expect(queries.map { |event| event.payload[:label] }.grep(/(?:Delete|Update|Insert)Keyword\z/)).to eq(
      %w(FilterQueries::DeleteKeyword FilterQueries::UpdateKeyword FilterQueries::InsertKeyword)
    )
  end

  it 'preserves the stock order of simultaneous parent and child validation errors' do
    params = { context: ['invalid'], filter_action: 'invalid', keywords_attributes: [{ keyword: 'x' * 513 }] }
    post '/api/v2/filters', headers: headers, params: params, as: :json

    expect(response).to have_http_status(422)
    expect(response.parsed_body[:error]).to eq(
      "Validation failed: Action is not included in the list, Keywords keyword is too long (maximum is 512 characters), Title can't be blank, Context None or invalid context supplied"
    )
  end

  it 'rejects foreign nested ids and does not change any rule or category', :aggregate_failures do
    foreign = Fabricate(:custom_filter_keyword)
    attributes = [{ id: keyword.id, keyword: 'changed' }, { id: foreign.id, _destroy: true }]

    put "/api/v2/filters/#{category.id}", headers: headers, params: { title: 'changed', keywords_attributes: attributes }

    expect(response).to have_http_status(404)
    expect(repository.find(category.id)).to have_attributes(title: 'category', keywords: contain_exactly(have_attributes(keyword: 'first')))
  end

  it 'returns expired and empty parents in v2 and keeps v1 scoped to keywords', :aggregate_failures do
    empty = Fabricate(:custom_filter, account: user.account, expires_at: 1.day.ago)
    Fabricate(:custom_filter_keyword)
    keyword

    get '/api/v2/filters', headers: headers
    expect(response.parsed_body.pluck(:id)).to contain_exactly(empty.id.to_s, category.id.to_s)
    expect(response.parsed_body.find { |item| item[:id] == empty.id.to_s }).to include(keywords: [], statuses: [])

    get '/api/v1/filters', headers: headers
    expect(response.parsed_body.pluck(:id)).to eq([keyword.id.to_s])
  end
end
