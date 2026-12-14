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
      next unless value.present?

      scope = scope.merge(scope_for(key, value))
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
      CustomEmoji.local.ordered_by_category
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
