# frozen_string_literal: true

module NativeUnfavouriteReads
  PATH = %r{\A/api/v1/statuses/([1-9][0-9]{0,18})/unfavourite\z}
  private_constant :PATH

  module_function

  # Shared-auth admission seam: Rack can check the transport without looking up
  # a token or owner. The controller also checks the validated bearer owner.
  def request_id(request)
    return unless !Status.respond_to?(:plain_record?) && Status.respond_to?(:connection_pool)
    return unless request.post?
    return unless request.get_header('HTTP_AUTHORIZATION')

    path = request.path_info
    return unless path.ascii_only? && request.get_header('REQUEST_URI') == path

    id = path[PATH, 1]
    return unless id && id.to_i < 2**63
    mode = ENV['QSQL_UNFAVOURITE_AUTH_EXPERIMENT']
    return unless (mode.nil? && HomeTimelineDatabase.direct_available?) || (mode == '1' && request.get_header('HTTP_X_QSQL_WRITE') == '1')

    original = request.get_header('ORIGINAL_FULLPATH')
    return if original && original != path
    return unless %w(SCRIPT_NAME QUERY_STRING HTTP_CONTENT_ENCODING CONTENT_ENCODING).all? { |header| request.get_header(header).to_s.empty? }
    return unless NativeApiAuth.canonical_bodyless_bearer?(request)

    if request.respond_to?(:path_parameters)
      return unless request.path_parameters.values_at(:status_id, :action) == [id, 'destroy']
      return unless request.request_parameters.empty? && request.query_parameters.empty? && request.parameters['status_id'] == id
    end

    id.to_i
  end

  def find_entry(account_id, status_id)
    # An admitted entry miss does not repeat the favourite lookup. The kept
    # status read and its stock fallback are separate checkpoints.
    HomeTimelineDatabase.read_status_creation(ApplicationRecord) do |db|
      row = FavouriteQueries::Find.call(db, account_id:, status_id:)
      [row && FavouriteEntry.new(row)]
    end
  end

  def load_status(id)
    return unless ActiveRecord.query_transformers.empty? && !Status.current_scope && !Status.global_current_scope &&
                  Status.scope_for_association.values == Status.unscoped.recent.kept.values

    # Do not join this to the entry read or preload counters or render inputs.
    # Nil (absent or unavailable) leaves the caller on its original branch.
    row = HomeTimelineDatabase.read_status_creation(Status) { |db| NativeUnfavouriteReadQueries::KeptStatus.call(db, id:) }
    NativeApiAuth.instantiate(Status, row.to_h.stringify_keys) if row
  end
end
