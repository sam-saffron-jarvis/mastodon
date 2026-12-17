# frozen_string_literal: true

require 'rails_helper'

RSpec.describe GenerateAnnualReportWorker do
  let(:worker) { described_class.new }
  let(:account) { Fabricate(:account) }
  let(:year) { Date.current.year }
  let(:request_key) { "wrapstodon:#{account.id}:#{year}" }

  describe '#perform' do
    it 'stores one owned report, finishes the refresh, and keeps that report on rerun', :aggregate_failures do
      refresh = AsyncRefresh.create(request_key)

      expect { worker.perform(account.id, year) }.to change(GeneratedAnnualReport, :count).by(1)
      first = GeneratedAnnualReport.find_owned!(account.id, year)
      expect(first).to have_attributes(schema_version: AnnualReport::SCHEMA, share_key: be_present)
      expect(first.data).to include('time_series' => [{ 'month' => 12, 'followers' => 0, 'statuses' => 0 }])
      expect(refresh.reload).to be_finished

      expect { worker.perform(account.id, year) }.not_to change(GeneratedAnnualReport, :count)
      expect(GeneratedAnnualReport.find_owned!(account.id, year)).to have_attributes(id: first.id, share_key: first.share_key)
    end

    it 'returns true for a nonexistent account without creating a report or refresh', :aggregate_failures do
      missing = 123_123_123
      expect { expect(worker.perform(missing, year)).to be(true) }.not_to change(GeneratedAnnualReport, :count)
      expect(AsyncRefresh.exists?("wrapstodon:#{missing}:#{year}")).to be(false)
    end
  end

  describe '.delete_for_account' do
    it 'deletes both viewed and pending reports for the owner and keeps the foreign year', :aggregate_failures do
      pending = Fabricate(:generated_annual_report, account:)
      viewed = Fabricate(:generated_annual_report, account:, viewed_at: Time.current)
      foreign = Fabricate(:generated_annual_report, year: pending.year)

      GeneratedAnnualReport.delete_for_account(account.id)

      expect { pending.reload }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect { viewed.reload }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect(foreign.reload).to be_persisted
    end
  end

  context 'with committed fixtures', :clean_committed_records, use_transactional_tests: false do
    include_context 'with the standalone writer'

    it 'stores report data as a JSON object, not an encoded string' do
      owner = account
      with_standalone_writer { worker.perform(owner.id, year) }
      report = GeneratedAnnualReport.find_owned!(owner.id, year)
      stored_type = ApplicationRecord.lease_connection.select_value(<<~SQL.squish)
        SELECT jsonb_typeof(data) FROM generated_annual_reports WHERE id = #{Integer(report.id)}
      SQL

      expect(stored_type).to eq('object')
      expect(report.data).to include('top_statuses' => a_hash_including('by_reblogs' => nil))
    end

    it 'finishes even if another worker commits the same account and year during the read phase' do
      owner = account
      target_year = year
      refresh = AsyncRefresh.create(request_key)
      winner = nil
      allow(AnnualReport::Queries::TopHashtags).to receive(:call).and_wrap_original do |query, db, **binds|
        rows = query.call(db, **binds)
        on_separate_database_connection(ApplicationRecord) do
          winner = GeneratedAnnualReport.create(account_id: owner.id, year: target_year, schema_version: 2, data: {}, share_key: 'winner')
        end
        rows
      end

      with_standalone_writer { worker.perform(owner.id, target_year) }

      expect(GeneratedAnnualReport.find_owned!(owner.id, target_year)).to have_attributes(id: winner.id, share_key: 'winner')
      expect(refresh.reload).to be_finished
    end
  end
end
