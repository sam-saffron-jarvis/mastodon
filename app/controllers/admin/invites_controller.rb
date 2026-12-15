# frozen_string_literal: true

module Admin
  class InvitesController < BaseController
    def index
      authorize :invite, :index?

      @invites = filtered_invites
      @invite  = Invite.new
    end

    def create
      authorize :invite, :create?

      @invite      = Invite.new(resource_params)
      @invite.user = current_user

      if @invite.save
        redirect_to admin_invites_path
      else
        @invites = filtered_invites
        render :index
      end
    end

    def destroy
      @invite = Invite.find(params[:id])
      authorize @invite, :destroy?
      @invite.expire!
      redirect_to admin_invites_path
    end

    def deactivate_all
      authorize :invite, :deactivate_all?
      Invite.expire_available!
      redirect_to admin_invites_path
    end

    private

    def resource_params
      params
        .expect(invite: [:max_uses, :expires_in, :autofollow])
    end

    def filtered_invites
      InviteFilter.new(filter_params).results(page: params[:page])
    end

    def filter_params
      params.slice(*InviteFilter::KEYS).permit(*InviteFilter::KEYS)
    end
  end
end
