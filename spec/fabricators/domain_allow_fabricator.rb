# frozen_string_literal: true

# The retired DomainAllow model is replaced by NativeDomainAllow. Fabricating
# returns a persisted candidate: `id`, `domain` and `created_at` read back from
# the insert exactly like the ActiveRecord record did.
Fabricator(:domain_allow, class_name: 'NativeDomainAllow::Candidate') do
  domain { sequence(:domain) { |i| "example#{i}.com" } }
end
