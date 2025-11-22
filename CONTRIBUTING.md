# Contributing to Power BI Automation

Thank you for your interest in contributing to the Power BI Automation project! This document provides guidelines and instructions for contributing.

## Code of Conduct

- Be respectful and considerate
- Welcome newcomers and help them learn
- Focus on constructive feedback
- Respect different viewpoints and experiences

## Getting Started

1. Fork the repository
2. Clone your fork: `git clone <your-fork-url>`
3. Create a branch: `git checkout -b feature/your-feature-name`
4. Make your changes
5. Test your changes thoroughly
6. Submit a pull request

## Development Setup

### Prerequisites

- Windows 10/11 or Windows Server 2016+
- PowerShell 5.1 or later
- Git

### Setup Steps

1. Clone the repository
2. Set execution policy (if needed):
   ```powershell
   Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope CurrentUser
   ```
3. Install required modules:
   ```powershell
   Install-Module -Name Pester -Scope CurrentUser -Force
   Install-Module -Name PSScriptAnalyzer -Scope CurrentUser -Force
   ```

## Code Standards

### PowerShell Best Practices

- Use approved verbs (Get, Set, New, Remove, etc.)
- Follow PowerShell naming conventions (PascalCase for functions, nouns)
- Include comprehensive comment-based help for all functions
- Use `[CmdletBinding()]` for advanced functions
- Validate all input parameters
- Handle errors gracefully with try-catch blocks
- Use Write-Verbose for detailed logging
- Avoid Write-Host unless necessary for user interaction

### Code Style

- Use 4 spaces for indentation (no tabs)
- Use meaningful variable names
- Keep functions focused on a single responsibility
- Limit function length (aim for < 100 lines)
- Add comments for complex logic
- Use consistent formatting

### Example Function Template

```powershell
function Get-ExampleFunction {
    <#
    .SYNOPSIS
    Brief description of what the function does
    
    .DESCRIPTION
    Detailed description of the function's purpose and behavior
    
    .PARAMETER ParameterName
    Description of the parameter
    
    .OUTPUTS
    Description of what the function returns
    
    .EXAMPLE
    Get-ExampleFunction -ParameterName "value"
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$ParameterName
    )
    
    try {
        # Function implementation
        return $result
    }
    catch {
        Write-Error "Error message: $($_.Exception.Message)"
        throw
    }
}
```

## Testing

### Running Tests

```powershell
# Run all tests
Invoke-Pester -Path Tests\

# Run specific test file
Invoke-Pester -Path Tests\PowerBI-Common.Tests.ps1

# Run with coverage
Invoke-Pester -Path Tests\ -CodeCoverage Modules\PowerBI-Common\PowerBI-Common.psm1
```

### Writing Tests

- Write tests for all new functions
- Test both success and failure scenarios
- Use descriptive test names
- Mock external dependencies
- Aim for 80%+ code coverage

### Example Test

```powershell
Describe "Get-ExampleFunction" {
    It "Returns expected result for valid input" {
        $result = Get-ExampleFunction -ParameterName "test"
        $result | Should -Be "expected"
    }
    
    It "Throws error for invalid input" {
        { Get-ExampleFunction -ParameterName $null } | Should -Throw
    }
}
```

## Code Analysis

### Running PSScriptAnalyzer

```powershell
Invoke-ScriptAnalyzer -Path Modules\ -Recurse
```

### Fixing Issues

- Fix all critical and warning issues
- Review informational issues and fix where appropriate
- Use `-Fix` parameter to auto-fix some issues:
  ```powershell
  Invoke-ScriptAnalyzer -Path Modules\ -Recurse -Fix
  ```

## Pull Request Process

1. **Update Documentation**: Update README.md, CHANGELOG.md, and function help as needed
2. **Run Tests**: Ensure all tests pass
3. **Run Code Analysis**: Fix any issues reported by PSScriptAnalyzer
4. **Update Version**: Update version numbers in module manifests if needed
5. **Create PR**: Submit pull request with clear description

### PR Description Template

```markdown
## Description
Brief description of changes

## Type of Change
- [ ] Bug fix
- [ ] New feature
- [ ] Breaking change
- [ ] Documentation update

## Testing
Describe how you tested your changes

## Checklist
- [ ] Code follows style guidelines
- [ ] Tests added/updated
- [ ] Documentation updated
- [ ] No breaking changes (or documented)
```

## Commit Messages

Use clear, descriptive commit messages:

- Use present tense ("Add feature" not "Added feature")
- First line should be < 50 characters
- Add detailed description if needed
- Reference issue numbers if applicable

Examples:
```
Add retry logic to network operations
Fix credential validation bug
Update documentation for new module structure
```

## Security

- Never commit credentials or sensitive data
- Use SecureString for password parameters
- Validate all user inputs
- Follow security best practices
- Report security issues privately

## Questions?

If you have questions, please:
- Open an issue for discussion
- Check existing documentation
- Review existing code for examples

Thank you for contributing!

