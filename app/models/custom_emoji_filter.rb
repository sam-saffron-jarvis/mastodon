# frozen_string_literal: true

class CustomEmojiFilter
  KEYS = %i(
    local
    remote
    by_domain
    shortcode
  ).freeze

  IGNORED_PARAMS = %w(page).freeze

  attr_reader :params

  def initialize(params)
    @params = params
  end

  def results
    scope = CustomEmoji.alphabetic

    relevant_params.each do |key, value|
      next if IGNORED_PARAMS.include?(key.to_s)

      scope.merge!(scope_for(key, value)) if value.present?
    end

    scope
  end

  private

  def relevant_params
    params.tap do |args|
      args.delete(:by_domain) if args[:local].present?
    end
  end

  def scope_for(key, value)
    case key.to_s
    when 'local'
      category_table = CustomEmojiCategory.arel_table
      join = CustomEmoji.arel_table
        .join(category_table, Arel::Nodes::OuterJoin)
        .on(category_table[:id].eq(CustomEmoji.arel_table[:category_id]))
        .join_sources
      CustomEmoji.local.joins(join).reorder(category_table[:name].asc.nulls_first).order(shortcode: :asc)
    when 'remote'
      CustomEmoji.remote
    when 'by_domain'
      CustomEmoji.where(domain: value)
    when 'shortcode'
      CustomEmoji.search(value.strip)
    else
      raise Mastodon::InvalidParameterError, "Unknown filter: #{key}"
    end
  end
end
