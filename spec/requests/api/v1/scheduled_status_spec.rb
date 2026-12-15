# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Scheduled Statuses' do
  include_context 'with API authentication'

  let(:scopes) { 'read:statuses write:statuses' }
  let(:future) { Time.now.utc + 20.hours }

  def capture_sql
    events = []
    subscription = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
      events << payload[:sql]
    end
    yield
    events
  ensure
    ActiveSupport::Notifications.unsubscribe(subscription)
  end

  describe 'GET /api/v1/scheduled_statuses' do
    context 'when not authorized' do
      it 'SS-RD-02 returns http unauthorized' do
        get api_v1_scheduled_statuses_path

        expect(response)
          .to have_http_status(401)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end

    context 'with wrong scope' do
      before do
        get api_v1_scheduled_statuses_path, headers: headers
      end

      it_behaves_like 'forbidden for wrong scope', 'write write:statuses'
    end

    context 'with an application token' do
      let(:token) { Fabricate(:accessible_access_token, resource_owner_id: nil, scopes: 'read:statuses') }

      it 'SS-RD-02 returns http unprocessable entity' do
        get api_v1_scheduled_statuses_path, headers: headers

        expect(response)
          .to have_http_status(422)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end

    context 'with correct scope' do
      let(:scopes) { 'read:statuses' }

      context 'without scheduled statuses' do
        it 'SS-FIX-03 returns http success without json' do
          get api_v1_scheduled_statuses_path, headers: headers

          expect(response)
            .to have_http_status(200)
          expect(response.content_type)
            .to start_with('application/json')

          expect(response.parsed_body)
            .to_not be_present
          expect(response.headers['Link']).to be_nil
        end
      end

      context 'with scheduled statuses' do
        let!(:rows) { Array.new(25) { |i| create_scheduled_status(account: user.account, scheduled_at: future + i.minutes, params: { 'i' => i }) } }

        it 'SS-FIX-01 returns the newest page and byte-identical serialization' do
          get api_v1_scheduled_statuses_path, headers: headers

          expect(response)
            .to have_http_status(200)
          expect(response.parsed_body.size).to eq 20
          expect(response.parsed_body.first['id']).to eq rows.last.id.to_s
          expect(response.body).to eq(
            ActiveModelSerializers::SerializableResource.new(
              rows.last(20).reverse, each_serializer: REST::ScheduledStatusSerializer
            ).to_json
          )
          expect(response.headers['Link']).to include("max_id=#{rows[-20].id}", "min_id=#{rows.last.id}")
        end

        it 'SS-FIX-02 caps at 40 and keeps the stock limit URL' do
          get api_v1_scheduled_statuses_path, params: { limit: '40' }, headers: headers

          expect(response.parsed_body.size).to eq 25
          expect(response.headers['Link']).to include('limit=40')
        end

        it 'SS-FIX-10 follows min_id in ascending selection and descending output' do
          get api_v1_scheduled_statuses_path, params: { min_id: rows[3].id.to_s }, headers: headers

          expect(response.parsed_body.pluck('id'))
            .to eq(rows[4..23].reverse.map { |row| row.id.to_s })
        end

        it 'SS-FIX-10 ignores blank cursors and applies max_id/since_id' do
          get api_v1_scheduled_statuses_path, params: { max_id: '', since_id: rows[19].id.to_s }, headers: headers

          expect(response.parsed_body.pluck('id'))
            .to eq(rows[20..24].reverse.map { |row| row.id.to_s })
        end

        it 'SS-FIX-10 treats a non-numeric cursor as NULL' do
          get api_v1_scheduled_statuses_path, params: { max_id: 'abc' }, headers: headers

          expect(response)
            .to have_http_status(200)
          expect(response.parsed_body).to eq []
          expect(response.headers['Link']).to be_nil
        end

        it 'SS-FIX-09 keeps the stock range error for an out-of-range cursor' do
          expect do
            get api_v1_scheduled_statuses_path, params: { max_id: '99999999999999999999' }, headers: headers
          end.to raise_error(ActiveModel::RangeError, /out of range/)
        end

        it 'SS-FIX-03 keeps the stock failure for a zero limit' do
          expect do
            get api_v1_scheduled_statuses_path, params: { limit: '0' }, headers: headers
          end.to raise_error(NoMethodError, /undefined method 'id' for nil/)
        end
      end
    end
  end

  describe 'GET /api/v1/scheduled_statuses/:id' do
    let(:scopes) { 'read:statuses' }
    let!(:scheduled_status) { create_scheduled_status(account: user.account, scheduled_at: future, params: { 'text' => 'read me' }) }

    it 'SS-RD-01 returns the scheduled status' do
      get api_v1_scheduled_status_path(scheduled_status.id), headers: headers

      expect(response)
        .to have_http_status(200)
      expect(response.body).to eq(
        ActiveModelSerializers::SerializableResource.new(
          scheduled_status, serializer: REST::ScheduledStatusSerializer
        ).to_json
      )
      expect(response.headers['Link']).to be_nil
    end

    it 'SS-FIX-04 returns not found for missing and foreign ids', :aggregate_failures do
      foreign = create_scheduled_status(account: Fabricate(:account), scheduled_at: future)

      get api_v1_scheduled_status_path(scheduled_status.id + 1), headers: headers
      expect(response).to have_http_status(404)
      expect(response.parsed_body).to eq('error' => 'Record not found')

      get api_v1_scheduled_status_path(foreign.id), headers: headers
      expect(response).to have_http_status(404)
    end

    it 'SS-FIX-09 casts odd id spellings like the retired find', :aggregate_failures do
      get api_v1_scheduled_status_path("+#{scheduled_status.id}"), headers: headers
      expect(response).to have_http_status(200)

      get api_v1_scheduled_status_path(" #{scheduled_status.id} "), headers: headers
      expect(response).to have_http_status(200)

      get api_v1_scheduled_status_path('abc'), headers: headers
      expect(response).to have_http_status(404)
    end

    it 'SS-FIX-09 returns not found, not a server error, for an out-of-range id' do
      get api_v1_scheduled_status_path('99999999999999999999'), headers: headers

      expect(response).to have_http_status(404)
    end

    it 'SS-RD-01 answers HEAD without a body' do
      head api_v1_scheduled_status_path(scheduled_status.id), headers: headers

      expect(response).to have_http_status(200)
      expect(response.body).to be_empty
    end
  end

  describe 'PUT /api/v1/scheduled_statuses/:id' do
    let(:scopes) { 'write:statuses' }
    let!(:scheduled_status) { create_scheduled_status(account: user.account, scheduled_at: future) }

    it 'SS-WR-04 reschedules and returns the stock serialization' do
      new_time = future + 1.hour

      put api_v1_scheduled_status_path(scheduled_status.id), params: { scheduled_at: new_time.iso8601(6) }, headers: headers

      expect(response)
        .to have_http_status(200)
      expect(response.parsed_body['scheduled_at']).to eq(new_time.iso8601(3))
      expect(scheduled_status_row(scheduled_status.id).scheduled_at.to_i).to eq(new_time.to_i)
    end

    it 'SS-WR-02 rejects a too-soon value with the stock text' do
      put api_v1_scheduled_status_path(scheduled_status.id), params: { scheduled_at: 4.minutes.from_now.iso8601 }, headers: headers

      expect(response)
        .to have_http_status(422)
      expect(response.parsed_body).to eq('error' => 'Validation failed: Scheduled at date must be in the future')
      expect(scheduled_status_row(scheduled_status.id).scheduled_at.to_i).to eq(scheduled_status.scheduled_at.to_i)
    end

    it 'SS-WR-04 coerces an invalid date to null' do
      put api_v1_scheduled_status_path(scheduled_status.id), params: { scheduled_at: 'not-a-date' }, headers: headers

      expect(response)
        .to have_http_status(200)
      expect(response.parsed_body['scheduled_at']).to be_nil
      expect(scheduled_status_row(scheduled_status.id).scheduled_at).to be_nil
    end

    it 'SS-WR-04 issues no update when the value is unchanged' do
      events = capture_sql do
        put api_v1_scheduled_status_path(scheduled_status.id), params: { scheduled_at: scheduled_status.scheduled_at.iso8601(6) }, headers: headers
      end

      expect(response).to have_http_status(200)
      expect(events.grep(/UPDATE "scheduled_statuses"/)).to be_empty
    end

    it 'SS-FIX-08 returns the daily limit text on update' do
      base_time = future.change(hour: 12)
      24.times { |i| create_scheduled_status(account: user.account, scheduled_at: base_time + i.minutes) }
      limited = create_scheduled_status(account: user.account, scheduled_at: base_time + 23.minutes)

      put api_v1_scheduled_status_path(limited.id), params: {}, headers: headers

      expect(response)
        .to have_http_status(422)
      expect(response.parsed_body).to eq('error' => 'Validation failed: You have exceeded the limit of 25 scheduled posts for today')
    end

    it 'SS-FIX-04 returns not found for a foreign row' do
      foreign = create_scheduled_status(account: Fabricate(:account), scheduled_at: future)

      put api_v1_scheduled_status_path(foreign.id), params: { scheduled_at: future.iso8601 }, headers: headers

      expect(response).to have_http_status(404)
      expect(scheduled_status_row(foreign.id)).to be_present
    end
  end

  describe 'DELETE /api/v1/scheduled_statuses/:id' do
    let(:scopes) { 'write:statuses' }
    let!(:media) { Fabricate(:media_attachment, account: user.account) }
    let!(:scheduled_status) { create_scheduled_status(account: user.account, scheduled_at: future, media: [media]) }

    it 'SS-WR-05 unlinks media and deletes the row' do
      delete api_v1_scheduled_status_path(scheduled_status.id), headers: headers

      expect(response)
        .to have_http_status(200)
      expect(response.parsed_body).to eq({})
      expect(scheduled_status_row(scheduled_status.id)).to be_nil
      expect(media.reload.scheduled_status_id).to be_nil
      expect(MediaAttachment.find_by(id: media.id)).to be_present
    end

    it 'SS-FIX-04 returns not found without deleting a foreign row' do
      foreign = create_scheduled_status(account: Fabricate(:account), scheduled_at: future)

      delete api_v1_scheduled_status_path(foreign.id), headers: headers

      expect(response).to have_http_status(404)
      expect(scheduled_status_row(foreign.id)).to be_present
    end
  end
end
