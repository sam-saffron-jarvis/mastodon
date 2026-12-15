# frozen_string_literal: true

class ResetWebAppSecret < ActiveRecord::Migration[5.2]
  disable_ddl_transaction!

  def up
    web_app = Doorkeeper::Application.web_app

    return if web_app.nil?

    web_app.renew_secret
    web_app.save!
  end

  def down; end
end
