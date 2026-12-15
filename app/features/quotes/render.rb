# frozen_string_literal: true

# Resolve the target at render time, not from a copy of the quote's create
# authorization. Do not fetch nested payload fields before visibility passes.
class Quotes::Render
  def initialize(quote, viewer, relationships: nil)
    @quote = quote
    @viewer = viewer
    @relationships = relationships
  end

  def state
    return @quote.state unless @quote.accepted?

    target = @quote.quoted_status
    return 'deleted' unless target

    filter_state(target) || @quote.state
  end

  def quoted_status(source_requested: false)
    return unless @quote.accepted? || source_requested

    target = @quote.quoted_status
    return if target.nil? || target.reblog? || filter_state(target) == 'unauthorized'

    target
  end

  private

  def filter_state(target)
    if @viewer && @relationships
      @relationships.preload_quote_author_relations!(@viewer)
      @relationships = nil
    end

    Quotes::Visibility.filter_state(target, @viewer)
  end
end
