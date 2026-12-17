# frozen_string_literal: true

class InvitesController < ApplicationController
  include Authorization

  layout 'admin'

  before_action :authenticate_user!

  def index
    authorize :invite, :create?

    @invites = invites
    @invite  = Invite.new
  end

  def create
    authorize :invite, :create?

    @invite = Invite.create_for_user(current_user, resource_params)

    if @invite.persisted?
      redirect_to invites_path
    else
      @invites = invites
      render :index
    end
  end

  def destroy
    @invite = Invite.find_owned!(current_user.id, params[:id])
    authorize @invite, :destroy?
    @invite.expire!
    redirect_to invites_path
  end

  private

  def invites
    Invite.for_owner(current_user.id)
  end

  def resource_params
    params.expect(invite: [:max_uses, :expires_in, :autofollow, :comment])
  end
end
