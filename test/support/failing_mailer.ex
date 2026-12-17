defmodule Espikning.FailingMailer do
  use Swoosh.Adapter

  def deliver(email, _) do
    send(self(), :delivery_attempted)
    {:error, {:smtp, email.to}}
  end
end
