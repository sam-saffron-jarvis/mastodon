# frozen_string_literal: true

Fabricator(:list, from: Lists::List) do
  account { Fabricate.build(:account) }
  title 'MyString'
end
