# frozen_string_literal: true

Fabricator(:custom_filter_keyword, from: 'Filters::Keyword') do
  custom_filter { Fabricate(:custom_filter) }
  keyword 'discourse'

  after_create do |keyword|
    filter = keyword.custom_filter
    saved = FilterRepository.new(Account.find(filter.account_id)).create_keyword!(filter.id, keyword.attributes.slice('keyword', 'whole_word'))
    keyword.assign_attributes(saved.attributes)
  end
end
