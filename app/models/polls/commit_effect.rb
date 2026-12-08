# frozen_string_literal: true

module Polls
  # A vote's after-create effect must keep its slot among Rails record callbacks,
  # including when a savepoint commits into an outer transaction. A transaction
  # block callback instead runs after all of the record callbacks.
  class CommitEffect
    class_attribute :run_commit_callbacks_on_first_saved_instances_in_transaction, default: true

    def initialize(vote)
      @vote = vote
    end

    def trigger_transactional_callbacks? = true
    def destroyed? = false
    def _new_record_before_last_commit = true
    def before_committed! = nil
    def rolledback!(**) = nil

    def committed!(should_run_callbacks:)
      @vote.increment_counter_cache if should_run_callbacks
    end
  end
end
