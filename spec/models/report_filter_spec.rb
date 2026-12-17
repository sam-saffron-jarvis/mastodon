# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ReportFilter do
  describe 'with empty params' do
    it 'defaults to unresolved reports list' do
      filter = described_class.new({})

      open_report = Fabricate(:report)
      Fabricate(:report, action_taken_at: 1.day.ago)
      expect(filter.api_page(limit: 20)).to eq([open_report])
    end
  end

  describe 'with invalid params' do
    it 'raises with key error' do
      filter = described_class.new(wrong: true)

      expect { filter.api_page(limit: 20) }.to raise_error(/wrong/)
    end
  end

  describe 'with valid params' do
    it 'combines filters on Report' do
      reporter = Fabricate(:account)
      target = Fabricate(:account)
      match = Fabricate(:report, account: reporter, target_account: target, action_taken_at: 1.day.ago)
      Fabricate(:report, account: reporter, target_account: target)
      Fabricate(:report, target_account: target, action_taken_at: 1.day.ago)
      Fabricate(:report, account: reporter, action_taken_at: 1.day.ago)
      filter = described_class.new(account_id: reporter.id.to_s, resolved: true, target_account_id: target.id.to_s)

      expect(filter.api_page(limit: 20)).to eq([match])
    end
  end

  context 'when given remote target_origin and also by_target_domain' do
    let!(:matching_report) { Fabricate :report, target_account: Fabricate(:account, domain: 'match.example') }
    let!(:non_matching_report) { Fabricate :report, target_account: Fabricate(:account, domain: 'other.example') }

    it 'preserves the domain value' do
      filter = described_class.new(by_target_domain: 'match.example', target_origin: 'remote')

      expect(filter.api_page(limit: 20))
        .to include(matching_report)
        .and not_include(non_matching_report)
    end
  end

  describe '#review_page' do
    it 'filters by domain and reporter before counting and paginating, with per-report evidence counts' do
      reporter = Fabricate(:account)
      target = Fabricate(:account, domain: 'matches.example')
      first = Fabricate(:report, account: reporter, target_account: target)
      second = Fabricate(:report, account: reporter, target_account: target)
      second.attach_collection_evidence!(Fabricate(:collection, account: target).id)
      Fabricate(:report, account: reporter, target_account: target, action_taken_at: 1.day.ago)
      Fabricate(:report, account: reporter)
      Fabricate(:report, target_account: target)
      allow(Kaminari.config).to receive(:default_per_page).and_return(1)

      filter = described_class.new(account_id: reporter.id, target_origin: 'remote', by_target_domain: 'MATCHES.EXAMPLE')
      newest, evidence = filter.review_page(1)
      oldest, = filter.review_page(2)

      expect(newest.total_count).to eq 2
      expect(newest.to_a).to eq [second]
      expect(oldest.to_a).to eq [first]
      expect(evidence.fetch(second.id).collection_count).to eq 1
    end
  end
end
