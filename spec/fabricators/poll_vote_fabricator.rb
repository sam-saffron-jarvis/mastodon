# frozen_string_literal: true

Fabricator(:poll_vote, class_name: 'Polls::Vote') do
  account { Fabricate.build(:account) }
  poll
  choice 0

  before_create do |vote|
    vote.account.save! unless vote.account.persisted?
    vote.poll.save! unless vote.poll.persisted?
  end
end
