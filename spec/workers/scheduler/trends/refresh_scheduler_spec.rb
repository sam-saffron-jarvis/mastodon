# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Scheduler::Trends::RefreshScheduler do
  let(:worker) { described_class.new }

  describe '#perform', :clean_committed_records, use_transactional_tests: false do
    include_context 'with the standalone writer'

    it 'stores new trends, removes decayed trends, and ranks each type' do
      tag = Fabricate(:tag, trendable: true)
      link = Fabricate(:preview_card, language: 'en', trendable: true)
      status = Fabricate(:status, language: 'en', trendable: true, created_at: 1.minute.ago)
      status.status_stat.favourites_count = 5
      StatusFixture.counts(status.status_stat)
      old_tag = Fabricate(:tag_trend, language: '')
      old_link = Fabricate(:preview_card_trend, language: 'en')
      old_status = Fabricate(:status_trend, language: 'en')

      5.times do |i|
        Trends.tags.add(tag, i)
        Trends.links.add(link, i)
      end
      Trends.statuses.add(status, 1)

      with_standalone_writer { worker.perform }

      expect(TagTrend.find_by(tag_id: tag.id)).to have_attributes(allowed: true, rank: 1)
      expect(PreviewCardTrend.find_by(preview_card_id: link.id)).to have_attributes(allowed: true, rank: 1)
      expect(StatusTrend.find_by(status_id: status.id)).to have_attributes(allowed: true, rank: 1)
      expect(TagTrend.find_by(tag_id: old_tag.tag_id)).to be_nil
      expect(PreviewCardTrend.find_by(preview_card_id: old_link.preview_card_id)).to be_nil
      expect(StatusTrend.find_by(status_id: old_status.status_id)).to be_nil
    end
  end
end
