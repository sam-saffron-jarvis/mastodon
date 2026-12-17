# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Admin Trends Tags' do
  describe 'GET /admin/trends/tags' do
    before { sign_in Fabricate(:admin_user) }

    it 'shows the pending count for ranked tags that requested review', :aggregate_failures do
      pending = Fabricate(:tag, requested_review_at: 5.minutes.ago)
      Fabricate(:tag_trend, tag: pending)
      Fabricate(:tag_trend, tag: Fabricate(:tag, requested_review_at: 1.day.ago, reviewed_at: 1.hour.ago))
      Fabricate(:tag, requested_review_at: 5.minutes.ago)

      get admin_trends_tags_path(status: 'pending_review')

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("#{I18n.t('admin.accounts.moderation.pending')} (1)")
      expect(response.body).to include(pending.name)
    end
  end

  describe 'POST /admin/trends/tags/batch' do
    before { sign_in Fabricate(:admin_user) }

    it 'gracefully handles invalid nested params' do
      post batch_admin_trends_tags_path(trends_tag_batch: 'invalid')

      expect(response)
        .to redirect_to(admin_trends_tags_path)
    end
  end
end
