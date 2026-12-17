# frozen_string_literal: true

# == Schema Information
#
# Table name: status_pins
#
#  id         :bigint(8)        not null, primary key
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  account_id :bigint(8)        not null
#  status_id  :bigint(8)        not null
#
# Validation input only. StatusPins locks the current status before validating.
class StatusPin
  include ActiveModel::Model

  attr_accessor :account, :status

  validates_with StatusPinValidator

  def self.i18n_scope = :activerecord
  def account_id = account&.id
  def status_id = status&.id
end
