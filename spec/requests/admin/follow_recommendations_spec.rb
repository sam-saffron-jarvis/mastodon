# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Admin Follow Recommendations' do
  describe 'PUT /admin/follow_recommendations' do
    before { sign_in Fabricate(:admin_user) }

    it 'gracefully handles invalid nested params' do
      put admin_follow_recommendations_path(form_account_batch: 'invalid')

      expect(response)
        .to redirect_to(admin_follow_recommendations_path)
    end
  end

  describe 'GET /admin/follow_recommendations' do
    before { sign_in Fabricate(:admin_user) }

    it 'prioritizes the chosen language before rank, excluding suppressed and unsummarized candidates' do
      local_high = recommended_account('en', 5)
      local_low = recommended_account('en', 1)
      other_language = recommended_account('fr', 20)
      suppressed = recommended_account('en', 50)
      FollowRecommendationSuppression.create!(account_id: suppressed.id)
      without_summary = Fabricate(:account)
      FollowRecommendation.create!(account_id: without_summary.id, rank: 100, reason: ['most_followed'])

      get admin_follow_recommendations_path(language: 'en')

      expect(response).to have_http_status(:ok)
      expect(listed_account_ids).to eq([local_high.id, local_low.id, other_language.id])
    end

    it 'pages suppressed accounts independently of whether they have summaries or current recommendations' do
      older = Fabricate(:account)
      newer = Fabricate(:account)
      FollowRecommendationSuppression.create!(account_id: older.id)
      FollowRecommendationSuppression.create!(account_id: newer.id)
      allow(Account).to receive(:default_per_page).and_return(1)

      get admin_follow_recommendations_path(status: 'suppressed', page: 2)

      expect(response).to have_http_status(:ok)
      expect(listed_account_ids).to eq([older.id])
    end

    def recommended_account(language, rank)
      Fabricate(:account).tap do |account|
        AccountSummary.upsert(account_id: account.id, language:)
        FollowRecommendation.create!(account_id: account.id, rank:, reason: ['most_followed'])
      end
    end

    def listed_account_ids
      Nokogiri::HTML(response.body).css('input[name="form_account_batch[account_ids][]"]').map { |element| element['value'].to_i }
    end
  end
end
