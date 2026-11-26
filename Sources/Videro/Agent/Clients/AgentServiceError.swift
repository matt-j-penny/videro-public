enum AgentServiceError: Error {
    case unavailable(AgentModel)
    case refusal(AgentModel)
    case upstream(String)
}
