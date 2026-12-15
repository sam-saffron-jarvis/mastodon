# frozen_string_literal: true

module Account::AttributionDomains
  def can_be_attributed_from?(domain)
    variants = self.class.domain_variants(domain).to_set
    self[:attribution_domains].to_set.intersect?(variants)
  end
end
