# frozen_string_literal: true

module FollowRequestFixtures
  def fabricate_follow_request(account: Fabricate(:account), target_account: Fabricate(:account, locked: true), **)
    FollowRequests.create!(account:, target_account:, **)
  end
end

RSpec.configure { |config| config.include FollowRequestFixtures }
