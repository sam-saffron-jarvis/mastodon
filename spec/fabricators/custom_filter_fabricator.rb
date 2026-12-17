# frozen_string_literal: true

Fabricator(:custom_filter, from: 'Filters::Category') do
  transient :account
  account { Fabricate(:account) }
  expires_at nil
  phrase     'discourse'
  context    %w(home notifications)

  after_create { |filter, attrs| FilterRepository.new(attrs[:account]).create!(filter) }
end
