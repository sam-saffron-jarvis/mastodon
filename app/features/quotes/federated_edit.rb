# frozen_string_literal: true

module Quotes::FederatedEdit
  extend JsonLdHelper

  Change = Data.define(:quote, :approval_uri, :changed)
  private_constant :Change

  # An explicit edit may replace the relationship. Verification of the new
  # relationship runs only after the caller finishes its write transaction.
  def self.apply(status, parser)
    target_uri = parser.quote_uri
    unless parser.quote?
      quote = status.quote
      quote.destroy if quote
      status.preload_quote(nil) if quote
      return Change.new(quote: nil, approval_uri: nil, changed: !!quote)
    end

    approval_uri = fetchable_approval_uri(parser.quote_approval_uri)
    quote = status.quote
    changed = false
    if quote
      if quote.quoted_status && ActivityPub::TagManager.instance.uri_for(quote.quoted_status) != target_uri
        RevokeQuoteService.new.call(quote) if quote.quoted_account&.local? && quote.accepted?
        quote.destroy
        status.preload_quote(nil)
        quote = Quote.new(status:, approval_uri: nil, legacy: parser.legacy_quote?, state: parser.deleted_quote? ? :deleted : :pending)
        changed = true
      else
        clear_stale_approval(quote, approval_uri, parser)
      end
    else
      quote = Quote.new(status:, approval_uri: nil, legacy: parser.legacy_quote?)
      changed = true
    end

    status.preload_quote(quote)
    quote.save
    Change.new(quote:, approval_uri:, changed:)
  end

  # An implicit update can refresh a remote approval, but must not change
  # which post is quoted or alter an approval issued by this server.
  def self.refresh_approval(status, parser)
    target_uri = parser.quote_uri
    return if target_uri.blank?

    quote = status.quote
    return unless quote

    target = quote.quoted_status
    return if target && (ActivityPub::TagManager.instance.uri_for(target) != target_uri || target.local?)

    supplied_uri = parser.quote_approval_uri
    approval_uri = fetchable_approval_uri(supplied_uri)
    clear_stale_approval(quote, supplied_uri, parser)
    Change.new(quote:, approval_uri:, changed: false)
  end

  def self.fetchable_approval_uri(uri)
    uri unless unsupported_uri_scheme?(uri) || TagManager.instance.local_url?(uri)
  end
  private_class_method :fetchable_approval_uri

  def self.clear_stale_approval(quote, comparison_uri, parser)
    return unless quote.approval_uri.present? && quote.approval_uri != comparison_uri

    quote.approval_uri = nil
    quote.state = :pending
    quote.legacy = parser.legacy_quote?
    quote.save
  end
  private_class_method :clear_stale_approval
end
