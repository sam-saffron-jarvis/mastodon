# frozen_string_literal: true

module ReportEvidence
  PageEntry = Data.define(:statuses, :rules)
  private_constant :PageEntry

  # Staff review deliberately includes discarded posts and retired rules.
  # Use only references from these authorized reports, not a target's timeline.
  def self.for_review_page(reports)
    return {} if reports.empty?

    statuses = for_review(reports.flat_map { |report| Array(report.status_ids) }).index_by(&:id)
    rules = Rule.referenced_rules(reports.flat_map { |report| Array(report.rule_ids) }.uniq, translations: true).index_by(&:id)
    reports.to_h do |report|
      selected_statuses = Array(report.status_ids).uniq.sort.reverse.filter_map { |id| statuses[id] }
      selected_rules = Array(report.rule_ids).uniq.filter_map { |id| rules[id] }.sort_by { |rule| [rule.priority, rule.id] }
      [report.id, PageEntry.new(selected_statuses, selected_rules)]
    end
  end

  def self.statuses(ids)
    Report.read { |db| ReportQueries::EvidenceStatuses.call(db, ids: status_ids(ids)) }
      .map { |row| Status.instantiate(row.to_h) }
  end

  def self.for_review(ids)
    Report.read { |db| ReportQueries::EvidenceForReview.call(db, ids: status_ids(ids)) }.map do |row|
      status = Status.instantiate(row.status)
      status.preload_account(Account.instantiate(row.author))
      status.preload_application(row.application && Doorkeeper::Application.instantiate(row.application))
      status.preload_media_attachments(Array(row.media).map { |data| MediaAttachment.instantiate(data).preload_status(status.discarded? ? nil : status) })
      card_link = row.card_link && PreviewCardsStatus.instantiate(row.card_link)
      card_link&.preload_preview_card(row.card && PreviewCard.instantiate(row.card))
      status.preload_preview_cards_status(card_link)
    end
  end

  def self.status_ids(ids)
    ids.filter_map { |id| Status.cast_id(id) }.uniq
  end
  private_class_method :status_ids
end
