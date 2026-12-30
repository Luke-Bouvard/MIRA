function Join-MiraIdentityGroup {
    <#
    .SYNOPSIS
        Joins the groups of two items, the union step of union-find.

    .DESCRIPTION
        Parent holds for each item the number of another item of its group. The first item of a group
        points to itself. The function changes Parent in place, so it returns nothing.

        The lowest number always becomes the first item of the joined group. Parent[i] is therefore
        never higher than i, and one pass from the first item to the last finds the group of every
        item: Parent[i] = Parent[Parent[i]].

    .PARAMETER Parent
        The groups. Start with every item in a group of its own: 0, 1, 2 and so on.

    .PARAMETER First
        The number of an item.

    .PARAMETER Second
        The number of another item.

    .EXAMPLE
        [int[]] $parent = @(0, 1, 2)
        Join-MiraIdentityGroup -Parent $parent -First 0 -Second 2

        Makes $parent 0, 1, 0: the first and the third item are one group.

    .OUTPUTS
        None
    #>
    [CmdletBinding()]
    [OutputType([System.Void])]
    param(
        # The caller must pass an [int[]]: PowerShell converts any other list to a copy.
        [Parameter(Mandatory)]
        [int[]] $Parent,

        [Parameter(Mandatory)]
        [int] $First,

        [Parameter(Mandatory)]
        [int] $Second
    )

    # Each step also shortens the way for the next search.
    while ($Parent[$First] -ne $First) {
        $Parent[$First] = $Parent[$Parent[$First]]
        $First = $Parent[$First]
    }
    while ($Parent[$Second] -ne $Second) {
        $Parent[$Second] = $Parent[$Parent[$Second]]
        $Second = $Parent[$Second]
    }
    if ($First -lt $Second) {
        $Parent[$Second] = $First
    } else {
        $Parent[$First] = $Second
    }
}
