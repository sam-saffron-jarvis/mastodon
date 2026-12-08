# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native list writes', use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:lists'

  around do |example|
    DatabaseCleaner.cleaning { example.run }
  ensure
    Rails.application.load_seed
    Setting.registrations_mode = 'open'
  end

  before { Setting.registrations_mode = 'open' }

  def probe_list_write(opt_in: '1')
    ClimateControl.modify(QSQL_WRITE_EXPERIMENT: opt_in) do
      capture_notifications(/\A(?:native\.write_spike|sql\.qsql)\z/) { yield }
    end
  end

  def expect_list_write(events, endpoint, query)
    expect(events.select { |event| event.name == 'native.write_spike' }.map(&:payload))
      .to eq([{ endpoint: endpoint, path: :native, reason: :supported }])
    expect(events.filter_map { |event| event.payload[:label] }).to include(a_string_starting_with("NativeListWriteQueries::#{query}"))
  end

  let(:write_headers) { headers.merge('X-Qsql-Write' => '1') }

  it 'creates a list with the stock attributes and representation', :aggregate_failures do
    events = probe_list_write do
      post '/api/v1/lists', headers: write_headers, params: { title: 'Café', replies_policy: 'none', exclusive: 'true' }
    end

    list = user.account.owned_lists.sole
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq(id: list.id.to_s, title: 'Café', replies_policy: 'none', exclusive: true)
    expect_list_write(events, :list_create, 'InsertList')
  end

  it 'updates only the supplied changed field on the owned list', :aggregate_failures do
    list = Fabricate(:list, account: user.account, replies_policy: :followed, exclusive: true)
    events = probe_list_write do
      put "/api/v1/lists/#{list.id}", headers: write_headers, params: { title: 'Changed' }
    end

    expect(response).to have_http_status(:ok)
    expect(list.reload.attributes.symbolize_keys).to include(title: 'Changed', replies_policy: 'followed', exclusive: true)
    expect(response.parsed_body).to eq(id: list.id.to_s, title: 'Changed', replies_policy: 'followed', exclusive: true)
    expect_list_write(events, :list_update, 'UpdateList')
  end

  it 'deletes an empty owned list and runs the stock feed cleanup', :aggregate_failures do
    list = Fabricate(:list, account: user.account)
    allow(FeedManager.instance).to receive(:clean_feeds!).and_call_original

    events = probe_list_write { delete "/api/v1/lists/#{list.id}", headers: write_headers }

    expect(response).to have_http_status(:ok)
    expect(List.exists?(list.id)).to be(false)
    expect(FeedManager.instance).to have_received(:clean_feeds!).with(:list, [list.id]).once
    expect_list_write(events, :list_delete, 'DeleteList')
  end

  it 'keeps populated list deletion on Rails so dependent memberships are destroyed', :aggregate_failures do
    list = Fabricate(:list, account: user.account)
    membership = ListAccount.create!(list: list, account: user.account)

    events = probe_list_write { delete "/api/v1/lists/#{list.id}", headers: write_headers }

    expect(response).to have_http_status(:ok)
    expect(List.exists?(list.id)).to be(false)
    expect(ListAccount.exists?(membership.id)).to be(false)
    expect(events.map(&:payload)).to include(a_hash_including(endpoint: :list_delete, path: :stock))
    expect(events.map { |event| event.payload[:label] }).to_not include('NativeListWriteQueries::DeleteList')
  end

  it 'leaves the timestamp alone for unchanged list attributes', :aggregate_failures do
    list = Fabricate(:list, account: user.account, updated_at: 1.day.ago)

    events = probe_list_write do
      expect do
        patch "/api/v1/lists/#{list.id}", headers: write_headers, params: { title: list.title }
      end.to_not change { list.reload.updated_at }
    end

    expect(response).to have_http_status(:ok)
    expect(events.map(&:payload)).to include(a_hash_including(endpoint: :list_update, path: :stock))
  end

  it 'keeps invalid input on Rails even when opted in', :aggregate_failures do
    events = probe_list_write do
      post '/api/v1/lists', headers: write_headers, params: { title: '', replies_policy: 'invalid' }
    end

    expect(response).to have_http_status(422)
    expect(user.account.owned_lists).to be_empty
    expect(events.map(&:payload)).to include(a_hash_including(endpoint: :list_create, path: :stock))
    expect(events.map { |event| event.payload[:label] }).to_not include('NativeListWriteQueries::InsertList')
  end

  it 'does not probe without the environment flag', :aggregate_failures do
    events = probe_list_write(opt_in: nil) { post '/api/v1/lists', headers: write_headers, params: { title: 'Stock' } }

    expect(response).to have_http_status(:ok)
    expect(events.map(&:name)).to_not include('native.write_spike')
  end

  it 'does not probe without the header', :aggregate_failures do
    events = probe_list_write { post '/api/v1/lists', headers: headers, params: { title: 'Stock' } }

    expect(response).to have_http_status(:ok)
    expect(events.map(&:name)).to_not include('native.write_spike')
  end
end
