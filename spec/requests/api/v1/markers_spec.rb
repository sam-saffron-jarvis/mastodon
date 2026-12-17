# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'API Markers' do
  include_context 'with API authentication', oauth_scopes: 'read:statuses write:statuses'

  def index_statements(&block)
    labels = []
    subscriber = lambda do |_name, _start, _finish, _id, payload|
      labels << payload[:label] if payload[:label] == 'NativeMarkerQueries::Index'
    end
    ActiveSupport::Notifications.subscribed(subscriber, 'sql.qsql', &block)
    labels
  end

  describe 'GET /api/v1/markers' do
    subject { get '/api/v1/markers', headers: headers, params: params }

    let(:params) { { timeline: %w(home notifications) } }

    before do
      travel_to DateTime.parse('2026-03-15T12:34:56.789Z'), with_usec: true do
        create_marker(user, timeline: 'home', last_read_id: 123)
        create_marker(user, timeline: 'notifications', last_read_id: 456, lock_version: 2)
        create_marker(Fabricate(:user), timeline: 'home', last_read_id: 999)
      end
    end

    it 'returns the owned markers in scan order with the stock payload', :aggregate_failures do
      subject

      expect(response)
        .to have_http_status(200)
      expect(response.media_type)
        .to eq('application/json')
      expect(response.parsed_body.keys)
        .to eq(%w(home notifications))
      expect(response.parsed_body)
        .to eq(
          'home' => { 'last_read_id' => '123', 'version' => 0, 'updated_at' => '2026-03-15T12:34:56.789Z' },
          'notifications' => { 'last_read_id' => '456', 'version' => 2, 'updated_at' => '2026-03-15T12:34:56.789Z' }
        )
    end

    it 'accepts a single timeline' do
      params[:timeline] = 'notifications'

      subject

      expect(response.parsed_body.keys)
        .to eq(%w(notifications))
    end

    it 'returns an empty object without a timeline param' do
      params.delete(:timeline)

      subject

      expect(response).to have_http_status(200)
      expect(response.parsed_body)
        .to eq({})
    end

    it 'returns an empty object for an unknown timeline' do
      params[:timeline] = 'nope'

      subject

      expect(response.parsed_body)
        .to eq({})
    end

    it 'returns an empty object for empty and duplicate scan values', :aggregate_failures do
      get '/api/v1/markers', headers: headers, params: { timeline: ['', 'home', 'home'] }
      expect(response.parsed_body.keys)
        .to eq(%w(home))

      get '/api/v1/markers', headers: headers, params: { timeline: [] }
      expect(response.parsed_body)
        .to eq({})
    end

    it 'ignores non-string scalars that cannot match a timeline', :aggregate_failures do
      params[:timeline] = [123, nil]
      subject
      expect(response.parsed_body)
        .to eq({})
    end

    it 'keeps the stock TypeError for nested timeline params' do
      params[:timeline] = { '0' => 'home' }

      expect { subject }
        .to raise_error(TypeError, "can't cast ActionController::Parameters")
    end

    it 'skips SQL for an absent timeline list like the stock false relation', :aggregate_failures do
      absent = index_statements { get '/api/v1/markers', headers: headers, params: {} }
      expect(response.parsed_body).to eq({})
      expect(absent).to eq([])

      empty = index_statements { get '/api/v1/markers', headers: headers, params: { timeline: [] } }
      expect(response.parsed_body).to eq({})
      expect(empty).to eq(%w(NativeMarkerQueries::Index))

      unknown = index_statements { get '/api/v1/markers', headers: headers, params: { timeline: 'nope' } }
      expect(response.parsed_body).to eq({})
      expect(unknown).to eq(%w(NativeMarkerQueries::Index))
    end

    it 'raises before running any statement for a nested timeline param', :aggregate_failures do
      params[:timeline] = { '0' => 'home' }

      statements = index_statements do
        expect { subject }
          .to raise_error(TypeError, "can't cast ActionController::Parameters")
      end

      expect(statements).to eq([])
    end

    it 'requires the read scope' do
      get '/api/v1/markers',
          headers: { 'Authorization' => "Bearer #{Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'write:statuses').token}" },
          params: { timeline: 'home' }

      expect(response).to have_http_status(403)
      expect(response.parsed_body)
        .to eq('error' => 'This action is outside the authorized scopes')
    end
  end

  describe 'POST /api/v1/markers' do
    subject { post '/api/v1/markers', headers: headers, params: params, as: :json }

    context 'when no marker exists' do
      let(:params) { { home: { last_read_id: '69420' } } }

      it 'creates a marker with the stock insert-then-update version', :aggregate_failures do
        travel_to Time.utc(2026, 12, 1, 3, 4, 5, 123_000), with_usec: true do
          expect { subject }
            .to change { marker_rows(user).size }.by(1)
        end

        expect(response)
          .to have_http_status(200)
        expect(response.media_type)
          .to eq('application/json')
        expect(response.parsed_body)
          .to eq('home' => { 'last_read_id' => '69420', 'version' => 1, 'updated_at' => '2026-12-01T03:04:05.123Z' })
        expect(marker_rows(user))
          .to eq([['home', 69_420, 1]])
      end

      it 'creates a default marker when the timeline has no permitted change', :aggregate_failures do
        post '/api/v1/markers', headers: headers, params: { home: {} }, as: :json

        expect(response).to have_http_status(200)
        expect(response.parsed_body)
          .to match('home' => { 'last_read_id' => '0', 'version' => 0, 'updated_at' => be_present })
        expect(marker_rows(user))
          .to eq([['home', 0, 0]])
      end
    end

    context 'with multiple timelines' do
      let(:params) { { notifications: { last_read_id: '89345' }, home: { last_read_id: '69420' }, unknown: { last_read_id: '1' } } }

      it 'creates both in whitelist order and ignores unknown timelines', :aggregate_failures do
        subject

        expect(response)
          .to have_http_status(200)
        expect(response.parsed_body.keys)
          .to eq(%w(home notifications))
        expect(response.parsed_body)
          .to match(
            'home' => { 'last_read_id' => '69420', 'version' => 1, 'updated_at' => be_present },
            'notifications' => { 'last_read_id' => '89345', 'version' => 1, 'updated_at' => be_present }
          )
        expect(marker_rows(user))
          .to eq([['home', 69_420, 1], ['notifications', 89_345, 1]])
      end
    end

    context 'when a marker exists' do
      let(:params) { { home: { last_read_id: '70120' } } }

      before do
        create_marker(user, timeline: 'home', last_read_id: 69_420, lock_version: 3)
      end

      it 'updates the marker with one version bump', :aggregate_failures do
        travel_to Time.utc(2026, 12, 1, 3, 4, 5, 123_000), with_usec: true do
          expect { subject }
            .to_not(change { marker_rows(user).size })
        end

        expect(response)
          .to have_http_status(200)
        expect(response.parsed_body)
          .to eq('home' => { 'last_read_id' => '70120', 'version' => 4, 'updated_at' => '2026-12-01T03:04:05.123Z' })
        expect(marker_rows(user))
          .to eq([['home', 70_120, 4]])
      end

      it 'ignores the lock_version parameter' do
        post '/api/v1/markers', headers: headers, params: { home: { last_read_id: '8', lock_version: 99 } }, as: :json

        expect(response.parsed_body)
          .to include('home' => include('version' => 4))
      end
    end

    context 'when the value does not change' do
      let(:params) { { home: { last_read_id: '10' } } }

      let!(:marker) do
        create_marker(user, timeline: 'home', last_read_id: 10, lock_version: 7,
                            updated_at: Time.utc(2026, 1, 2, 3, 4, 5, 678_000))
      end

      it 'does not write the row or bump the version', :aggregate_failures do
        expect { subject }
          .to_not(change { marker_rows(user) })

        expect(response.parsed_body)
          .to eq('home' => { 'last_read_id' => '10', 'version' => 7, 'updated_at' => '2026-01-02T03:04:05.678Z' })
        expect(marker_row(marker.id).updated_at)
          .to eq(Time.utc(2026, 1, 2, 3, 4, 5, 678_000))
      end
    end

    context 'when a value fails validation' do
      let(:params) { { home: { last_read_id: '20' }, notifications: { last_read_id: nil } } }

      it 'rejects the request and rolls back the sibling timeline', :aggregate_failures do
        create_marker(user, timeline: 'home', last_read_id: 10, lock_version: 3)
        create_marker(user, timeline: 'notifications', last_read_id: 11)

        subject

        expect(response)
          .to have_http_status(422)
        expect(response.parsed_body)
          .to eq('error' => "Validation failed: Last read can't be blank")
        expect(marker_rows(user))
          .to eq([['home', 10, 3], ['notifications', 11, 0]])
      end

      it 'treats a blank string as blank', :aggregate_failures do
        post '/api/v1/markers', headers: headers, params: { home: { last_read_id: '' } }, as: :json

        expect(response)
          .to have_http_status(422)
        expect(response.parsed_body)
          .to eq('error' => "Validation failed: Last read can't be blank")
        expect(marker_rows(user))
          .to eq([])
      end
    end

    context 'with non-scalar values' do
      it 'drops them like strong parameters did, leaving the marker untouched', :aggregate_failures do
        post '/api/v1/markers', headers: headers, params: { home: { last_read_id: ['7'] } }, as: :json

        expect(response)
          .to have_http_status(200)
        expect(response.parsed_body).to include('home' => include('last_read_id' => '0', 'version' => 0))

        post '/api/v1/markers', headers: headers, params: { notifications: 'scalar' }, as: :json

        expect(response)
          .to have_http_status(200)
        expect(response.parsed_body)
          .to eq({})
      end
    end

    context 'with a non-numeric last_read_id' do
      it 'keeps the stock fresh-row version bump even though the cast value is 0' do
        post '/api/v1/markers', headers: headers, params: { notifications: { last_read_id: 'abc' } }, as: :json

        expect(response).to have_http_status(200)
        expect(response.parsed_body)
          .to match('notifications' => { 'last_read_id' => '0', 'version' => 1, 'updated_at' => be_present })
        expect(marker_rows(user))
          .to eq([['notifications', 0, 1]])
      end
    end

    it 'keeps the stock range error for values outside the bigint column' do
      expect do
        post '/api/v1/markers', headers: headers, params: { home: { last_read_id: 9_223_372_036_854_775_808 } }, as: :json
      end
        .to raise_error(ActiveModel::RangeError, /out of range for ActiveModel::Type::Integer with limit 8/)
    end

    it 'requires the write scope' do
      post '/api/v1/markers',
           headers: { 'Authorization' => "Bearer #{Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'read:statuses').token}" },
           params: { home: { last_read_id: '1' } },
           as: :json

      expect(response).to have_http_status(403)
    end
  end
end
