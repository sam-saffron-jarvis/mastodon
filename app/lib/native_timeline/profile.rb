# frozen_string_literal: true

module NativeTimeline
  # Shared by native pages and ordinary REST rendering. Deliberately expose
  # public profile fields only; viewer relationships use a separate snapshot.
  class Profile < Actor
    delegate :actor_type, :display_name, :note, :created_at, :updated_at, :locked, :discoverable,
             :indexable, :hide_collections, :show_media, :show_media_replies, :show_featured,
             :requested_deletion_at, :suspended_at, :silenced_at, :sensitized_at, :memorial,
             :feature_approval_policy, :moved_to_account_id, :followers_count, :following_count,
             :statuses_count, :last_status_at, :avatar_file_name, :avatar_content_type,
             :avatar_storage_schema_version, :avatar_description, :header_file_name,
             :header_content_type, :header_storage_schema_version, :header_description,
             :user_id, :role_id, to: :@row

    def sensitized? = !sensitized_at.nil?
    def silenced? = !silenced_at.nil?
    def suspended? = !instance_actor? && !suspended_at.nil?
    def deleted? = !instance_actor? && !requested_deletion_at.nil?
    def unavailable? = deleted? || suspended?
    def locked? = locked
    def discoverable? = !!discoverable
    def group? = actor_type == 'Group'
    def bot? = %w(Application Service).include?(actor_type)
    def moved? = !moved_to_account_id.nil?
    def memorial? = memorial
  end
end
