# frozen_string_literal: true

module NativeConversationIndex
  PATH = '/api/v1/conversations'
  PAGE_QUERY = /\A(?:limit|max_id|min_id|since_id)=[1-9][0-9]{0,18}(?:&(?:limit|max_id|min_id|since_id)=[1-9][0-9]{0,18}){0,3}\z/
  private_constant :PATH, :PAGE_QUERY

  module_function

  def request?(request)
    return false unless request.get_header('PATH_INFO') == PATH && request.get?

    query = request.get_header('QUERY_STRING').to_s
    return false unless query.empty? || (query.ascii_only? && PAGE_QUERY.match?(query))
    return false unless %w(SCRIPT_NAME HTTP_CONTENT_ENCODING CONTENT_ENCODING).all? { |header| request.get_header(header).to_s.empty? }

    uri = request.get_header('REQUEST_URI')
    original = request.get_header('ORIGINAL_FULLPATH')
    target = query.empty? ? PATH : "#{PATH}?#{query}"
    return false unless (uri || original) == target && (original.nil? || original == target)
    return false unless NativeApiAuth.canonical_bodyless_bearer?(request)

    options = {}
    unless query.empty?
      query.split('&').each do |pair|
        key, value = pair.split('=', 2)
        return false if options.key?(key) || value.to_i > 2**63 - 1

        options[key] = value
      end
    end
    return true unless request.respond_to?(:path_parameters)

    request.path_parameters == { controller: 'api/v1/conversations', action: 'index' } &&
      request.request_parameters.empty? && request.query_parameters == options && options.all? { |key, value| request.parameters[key] == value }
  end

  def page(account, limit, cursors)
    model = AccountConversation
    return unless account.instance_of?(Account) && account.local? && account.persisted?
    return unless ActiveRecord.query_transformers.empty? && !model.current_scope && !model.global_current_scope && !model.default_scopes?

    min_id = cursors[:min_id]&.to_i
    binds = { account_id: account.id, limit: }
    parts = [min_id ? :newer : :older]
    if (lower = min_id || cursors[:since_id]&.to_i)
      parts << :min_id
      binds[:min_id] = lower
    end
    if (max_id = cursors[:max_id]&.to_i)
      parts << :max_id
      binds[:max_id] = max_id
    end

    rows = HomeTimelineDatabase.read_status_creation(model) do |db|
      NativeConversationIndexQueries::Page.variant(*parts).call(db, **binds)
    end
    rows&.map { |row| NativeApiAuth.instantiate(model, row.to_h.stringify_keys) }
  end
end
