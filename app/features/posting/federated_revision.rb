# frozen_string_literal: true

module Posting::FederatedRevision
  def self.apply(status, parser, account:, graph_changed:)
    old_text = status.text
    old_warning = status.spoiler_text
    status.text = parser.processed_text
    status.spoiler_text = parser.processed_spoiler_text
    status.sensitive = account.sensitized? || parser.sensitive || false
    status.language = parser.language

    # Changes erased by sanitization do not create a visible revision.
    changed = visible_text_changed?(old_text, status.text) || old_warning.to_s != status.spoiler_text.to_s || graph_changed
    status.edited_at = parser.edited_at if changed
    Posting::Revision.commit!(status)
    changed
  end

  def self.visible_text_changed?(previous, current)
    return false if previous == current

    HtmlAwareFormatter.new(previous.to_s, false).to_s != HtmlAwareFormatter.new(current.to_s, false).to_s
  end
  private_class_method :visible_text_changed?
end
