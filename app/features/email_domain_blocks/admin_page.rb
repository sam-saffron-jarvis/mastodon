# frozen_string_literal: true

module EmailDomainBlocks::AdminPage
  def self.load(number:, domain:)
    limit = Kaminari.config.default_per_page
    offset = ([number.to_i, 1].max - 1) * limit
    filters = domain.present? ? [:matching] : []
    binds = domain.present? ? { domain: domain.to_s } : {}
    total, parents, children = EmailDomainBlock.read do |db|
      count = EmailDomainBlocks::Queries::ParentCount.variant(*filters).call(db, **binds)
      rows = EmailDomainBlocks::Queries::ParentPage.variant(*filters).call(db, **binds, limit:, offset:)
      child_rows = EmailDomainBlocks::Queries::Children.call(db, ids: rows.map(&:id))
      [count, rows, child_rows]
    end
    grouped = children.map { |row| EmailDomainBlock.from_row(row) }.group_by(&:parent_id)
    records = parents.map { |row| EmailDomainBlock.from_row(row).preload_children(grouped.fetch(row.id, [])) }
    Kaminari.paginate_array(records, total_count: total, limit:, offset:)
  end
end
