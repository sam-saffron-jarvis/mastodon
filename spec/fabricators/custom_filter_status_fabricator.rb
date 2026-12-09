# frozen_string_literal: true

Fabricator(:custom_filter_status, from: 'Filters::StatusRule') do
  transient :custom_filter
  custom_filter { Fabricate(:custom_filter) }
  status { Fabricate(:status) }

  after_create do |rule, attrs|
    filter = attrs[:custom_filter]
    saved = FilterRepository.new(Account.find(filter.account_id)).create_status_rule!(filter.id, status_id: rule.status.id)
    rule.assign_attributes(saved.attributes)
  end
end
