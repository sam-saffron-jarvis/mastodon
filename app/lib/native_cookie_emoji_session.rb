# frozen_string_literal: true

# Keep the cookie reads at their independent Devise, Warden and tracking
# checkpoints. A user lookup must not prefetch the activation or account.
module NativeCookieEmojiSession
  KEY = 'mastodon.qsql.cookie_emoji_session'
  PATH = '/api/v1/custom_emojis'
  ID = /\A[0-9a-f]{32}\z/
  MAX_ID = (2**63) - 1
  private_constant :PATH, :ID, :MAX_ID

  module AccountRead
    def account
      associated = association(:account)
      if !associated.loaded? && account_id && (rows = NativeCookieEmojiSession.read(Account, NativeSuggestionsAuthQueries::OwnerAccount, id: account_id))
        NativeApiAuth.preload(self, :account, NativeApiAuth.instantiate(Account, rows.first&.attributes))
      end
      super
    end
  end
  private_constant :AccountRead

  module_function

  def request?(request)
    return false unless request.get? && request.path_info == PATH && request.script_name.empty?
    return false unless request.authorization.nil? && request.get_header('QUERY_STRING').to_s.empty?
    return false unless %w(HTTP_CONTENT_ENCODING CONTENT_ENCODING X-HTTP_AUTHORIZATION X_HTTP_AUTHORIZATION REDIRECT_X_HTTP_AUTHORIZATION).all? { |header| !request.has_header?(header) }
    return false if request.has_header?('rack.methodoverride.original_method') || request.has_header?('HTTP_X_HTTP_METHOD_OVERRIDE')
    return false if request.get_header('HTTP_X_QSQL_NATIVE') == '1' || request.get_header('HTTP_X_QSQL_NATIVE_AUTH') == '1'
    return false unless [nil, PATH].include?(request.get_header('ORIGINAL_FULLPATH')) && [nil, PATH].include?(request.get_header('REQUEST_URI'))
    return false unless [nil, '', '0'].include?(request.get_header('CONTENT_LENGTH')) && !request.has_header?('HTTP_TRANSFER_ENCODING')
    return false unless request.get_header('RAW_POST_DATA').to_s.empty?

    input = request.get_header('rack.input')
    return false unless input.nil? || (input.instance_of?(StringIO) && input.size.zero?) || (defined?(Puma::NullIO) && input.instance_of?(Puma::NullIO))

    request.request_parameters.empty? && request.query_parameters.empty? && (request.path_parameters.keys - %i(controller action)).empty?
  end

  def stock_user_deserializer?
    serializer = User.method(:serialize_from_session)
    serializer.owner == User.singleton_class && serializer.source_location&.first == Rails.root.join('app/models/user.rb').to_s
  end

  def deserialize(env, data)
    return unless env[KEY] == :ready && data.is_a?(Array) && data.size == 2

    key, salt = data
    return unless key.is_a?(Array) && key.size == 1 && key.first.is_a?(Integer) && key.first.between?(1, MAX_ID) && salt.is_a?(String)

    rows = read(User, NativeSuggestionsAuthQueries::Owner, id: key.first)
    return unless rows

    user = NativeApiAuth.instantiate(User, rows.first&.attributes)
    actual_salt = user&.authenticatable_salt
    return [nil] unless actual_salt.present? && Devise.secure_compare(actual_salt.to_s, salt)

    env[KEY] = :user
    [user.extend(AccountRead)]
  end

  def owned(env, user, session_id)
    return unless env[KEY] == :user && session_id?(session_id) && user.instance_of?(User)

    rows = read(SessionActivation, NativeCustomEmojiQueries::OwnedActivation, user_id: user.id, session_id:)
    return unless rows

    activation = NativeApiAuth.instantiate(SessionActivation, rows.first&.attributes)
    if activation
      NativeApiAuth.preload(activation, :user, user)
      env[KEY] = :owned
    end
    [activation]
  end

  def tracking(session_id)
    return unless session_id?(session_id)

    rows = read(SessionActivation, NativeCustomEmojiQueries::TrackingActivation, session_id:)
    [NativeApiAuth.instantiate(SessionActivation, rows.first&.attributes)] if rows
  end

  def read(model, query, **binds)
    unless Mastodon::QsqlRuntime.ar_free?
      return unless ActiveRecord.query_transformers.empty?
      return if model.respond_to?(:current_scope) && (model.current_scope || model.global_current_scope || model.default_scopes?)
    end

    HomeTimelineDatabase.read_status_creation(model) { |db| [query.call(db, **binds)] }
  end

  def session_id?(value)
    value.is_a?(String) && value.ascii_only? && ID.match?(value)
  end
  private_class_method :session_id?
end
