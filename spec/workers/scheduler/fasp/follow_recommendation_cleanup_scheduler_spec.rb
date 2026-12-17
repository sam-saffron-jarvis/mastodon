# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Scheduler::Fasp::FollowRecommendationCleanupScheduler do
  let(:worker) { described_class.new }

  describe '#perform', feature: :fasp do
    before do
      Fabricate(:fasp_follow_recommendation, created_at: 2.days.ago)
    end

    it 'keeps records exactly at the retention boundary' do
      freeze_time do
        current = Fabricate(:fasp_follow_recommendation, created_at: Fasp::FollowRecommendation::MAX_AGE.ago)
        worker.perform
        expect(Fasp::FollowRecommendation.find(current.id).id).to eq(current.id)
      end
    end

    it 'deletes outdated recommendations' do
      expect { worker.perform }.to change(Fasp::FollowRecommendation, :count).by(-1)
    end
  end
end
