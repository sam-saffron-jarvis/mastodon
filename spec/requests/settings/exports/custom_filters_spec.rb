# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Settings / Exports / CustomFilters' do
  describe 'GET /settings/exports/custom_filters' do
    context 'with a signed in user who has custom_filters' do
      let(:user) { Fabricate(:user) }
      let(:filter) { Fabricate(:custom_filter, account: user.account, phrase: 'foo') }
      let(:other_filter) { Fabricate(:custom_filter, account: user.account, phrase: 'bar') }
      let!(:keyword) { Fabricate(:custom_filter_keyword, custom_filter: filter) }
      let!(:filter_keyword) { Fabricate(:custom_filter_keyword, keyword: 'something', custom_filter: filter, whole_word: false) }
      let!(:other_keyword) { Fabricate(:custom_filter_keyword, custom_filter: other_filter) }
      let!(:other_filter_keyword) { Fabricate(:custom_filter_keyword, keyword: 'something', custom_filter: other_filter, whole_word: false) }
      let!(:status_filter) { Fabricate(:custom_filter_status, custom_filter: filter) }
      let(:expected_response_body) do
        { 'custom_filters' => [
          {
            'title' => other_filter.phrase,
            'expires_at' => nil,
            'context' => other_filter.context,
            'action' => other_filter.action,
            'keywords_attributes' => [{
              'keyword' => other_keyword.keyword,
              'whole_word' => other_keyword.whole_word,
            }, {
              'keyword' => other_filter_keyword.keyword,
              'whole_word' => other_filter_keyword.whole_word,
            }],
            'statuses' => [],
          },
          {
            'title' => filter.phrase,
            'expires_at' => nil,
            'context' => filter.context,
            'action' => filter.action,
            'keywords_attributes' => [{
              'keyword' => keyword.keyword,
              'whole_word' => keyword.whole_word,
            }, {
              'keyword' => filter_keyword.keyword,
              'whole_word' => filter_keyword.whole_word,
            }],
            'statuses' => [ActivityPub::TagManager.instance.uri_for(status_filter.status)],
          },
        ] }
      end

      before do
        sign_in user
      end

      it 'batches local author lookups and preserves all ActivityPub URL forms', :aggregate_failures do
        username_account = Fabricate(:account, id_scheme: :username_ap_id)
        numeric_account = Fabricate(:account, id_scheme: :numeric_ap_id)
        remote_account = Fabricate(:account, domain: 'remote.example')
        note = Fabricate(:status, account: username_account)
        remote = Fabricate(:status, account: remote_account)
        boost = Fabricate(:status, account: numeric_account, reblog: note)
        foreign = Fabricate(:custom_filter, phrase: 'Foreign filter')
        Fabricate(:custom_filter_status, custom_filter: foreign)
        repository = FilterRepository.new(user.account)
        [note, remote, boost].each { |status| repository.create_status_rule!(filter.id, status_id: status.id) }
        stub_const('Filters::Export::STATUS_BATCH_SIZE', 2)

        events = capture_notifications('sql.qsql') { get '/settings/exports/custom_filters.json' }

        expect(response).to have_http_status(:ok)
        filters = response.parsed_body.fetch('custom_filters')
        expect(filters.pluck('title')).to eq(%w(bar foo))
        expected_uris = [status_filter.status, note, remote, boost].map { |status| ActivityPub::TagManager.instance.uri_for(status) }
        expect(filters.last.fetch('statuses')).to match_array(expected_uris)
        labels = events.map { |event| event.payload[:label] }
        expect(labels.count('Filters::Queries::ExportStatuses')).to eq(2)
        expect(labels).not_to include('StatusGraphQueries::StatusesByIds')
      end

      it 'returns a JSON with the custom filters' do
        get '/settings/exports/custom_filters.json'

        expect(response).to have_http_status(200)
        expect(response.content_type).to eq('application/json')
        expect(response.parsed_body).to eq(expected_response_body)
      end
    end
  end
end
