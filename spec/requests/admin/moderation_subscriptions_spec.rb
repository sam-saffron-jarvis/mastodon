# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Admin moderation subscriptions', feature: :moderation_subscriptions do
  it 'lists configured subscriptions in priority order for a permitted admin', :aggregate_failures do
    sign_in Fabricate(:admin_user)
    low = Fabricate(:moderation_subscription, priority: 8)
    high = Fabricate(:moderation_subscription, priority: 1)

    get admin_moderation_subscriptions_path

    expect(response).to have_http_status(:ok)
    links = Nokogiri::HTML(response.body).css('.applications-list .announcements-list__item__title')
    expect(links.map { |link| link['href'] }).to eq([admin_moderation_subscription_path(high), admin_moderation_subscription_path(low)])
  end

  it 'does not read subscription records without federation permissions' do
    role = Fabricate(:user_role, permissions: UserRole::FLAGS[:manage_reports])
    sign_in Fabricate(:user, role:)
    expect(ModerationSubscriptionQueries::AdminIndex).not_to receive(:call)

    get admin_moderation_subscriptions_path

    expect(response).to have_http_status(:forbidden)
  end
end
